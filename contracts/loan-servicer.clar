;; Credit Union Loan Servicer Contract
;; Manages loan applications, member accounts, repayments, and dividend distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-loan-already-exists (err u105))
(define-constant err-loan-not-active (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-already-member (err u108))

;; Interest rate: 5% annual (represented as 500 basis points)
(define-constant annual-interest-rate u500)
(define-constant basis-points u10000)

;; Data Variables
(define-data-var loan-id-nonce uint u0)
(define-data-var payment-id-nonce uint u0)
(define-data-var total-loans-issued uint u0)
(define-data-var total-loans-outstanding uint u0)
(define-data-var dividend-pool uint u0)

;; Data Maps
(define-map members
  principal
  {
    balance: uint,
    total-borrowed: uint,
    total-repaid: uint,
    credit-score: uint,
    join-date: uint,
    active-loans: uint
  }
)

(define-map loans
  uint
  {
    borrower: principal,
    amount: uint,
    interest-rate: uint,
    term-months: uint,
    balance-remaining: uint,
    monthly-payment: uint,
    status: (string-ascii 20),
    start-date: uint,
    last-payment-date: uint,
    payments-made: uint
  }
)

(define-map payments
  uint
  {
    loan-id: uint,
    borrower: principal,
    amount: uint,
    payment-date: uint,
    principal-amount: uint,
    interest-amount: uint
  }
)

(define-map dividend-history
  { member: principal, period: uint }
  { amount: uint, distribution-date: uint }
)

;; Read-only functions
(define-read-only (get-member-info (member principal))
  (ok (map-get? members member))
)

(define-read-only (get-loan-info (loan-id uint))
  (ok (map-get? loans loan-id))
)

(define-read-only (get-payment-info (payment-id uint))
  (ok (map-get? payments payment-id))
)

(define-read-only (get-member-balance (member principal))
  (ok (get balance (default-to 
    { balance: u0, total-borrowed: u0, total-repaid: u0, credit-score: u700, join-date: u0, active-loans: u0 }
    (map-get? members member)
  )))
)

(define-read-only (get-dividend-pool)
  (ok (var-get dividend-pool))
)

(define-read-only (get-total-loans-outstanding)
  (ok (var-get total-loans-outstanding))
)

(define-read-only (calculate-interest (principal-amt uint) (months uint))
  (let
    (
      (annual-interest (/ (* principal-amt annual-interest-rate) basis-points))
      (total-interest (/ (* annual-interest months) u12))
    )
    (ok total-interest)
  )
)

(define-read-only (get-dividend-info (member principal) (period uint))
  (ok (map-get? dividend-history { member: member, period: period }))
)

;; Public functions
(define-public (register-member)
  (let
    (
      (member tx-sender)
    )
    (asserts! (is-none (map-get? members member)) err-already-member)
    (ok (map-set members member {
      balance: u0,
      total-borrowed: u0,
      total-repaid: u0,
      credit-score: u700,
      join-date: block-height,
      active-loans: u0
    }))
  )
)

(define-public (deposit-funds (amount uint))
  (let
    (
      (member tx-sender)
      (member-data (unwrap! (map-get? members member) err-not-found))
      (current-balance (get balance member-data))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (ok (map-set members member
      (merge member-data { balance: (+ current-balance amount) })
    ))
  )
)

(define-public (apply-for-loan (amount uint) (term-months uint))
  (let
    (
      (borrower tx-sender)
      (member-data (unwrap! (map-get? members borrower) err-not-found))
      (new-loan-id (+ (var-get loan-id-nonce) u1))
      (interest (unwrap! (calculate-interest amount term-months) err-invalid-amount))
      (total-amount (+ amount interest))
      (monthly-payment (/ total-amount term-months))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> term-months u0) err-invalid-amount)
    (asserts! (>= (get credit-score member-data) u600) err-unauthorized)
    
    (map-set loans new-loan-id {
      borrower: borrower,
      amount: amount,
      interest-rate: annual-interest-rate,
      term-months: term-months,
      balance-remaining: total-amount,
      monthly-payment: monthly-payment,
      status: "pending",
      start-date: u0,
      last-payment-date: u0,
      payments-made: u0
    })
    
    (var-set loan-id-nonce new-loan-id)
    (ok new-loan-id)
  )
)

(define-public (approve-loan (loan-id uint))
  (let
    (
      (loan-data (unwrap! (map-get? loans loan-id) err-not-found))
      (borrower (get borrower loan-data))
      (member-data (unwrap! (map-get? members borrower) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status loan-data) "pending") err-invalid-status)
    
    (map-set loans loan-id
      (merge loan-data { 
        status: "active",
        start-date: block-height
      })
    )
    
    (map-set members borrower
      (merge member-data {
        balance: (+ (get balance member-data) (get amount loan-data)),
        total-borrowed: (+ (get total-borrowed member-data) (get amount loan-data)),
        active-loans: (+ (get active-loans member-data) u1)
      })
    )
    
    (var-set total-loans-issued (+ (var-get total-loans-issued) u1))
    (var-set total-loans-outstanding (+ (var-get total-loans-outstanding) (get balance-remaining loan-data)))
    (ok true)
  )
)

(define-public (make-payment (loan-id uint) (amount uint))
  (let
    (
      (loan-data (unwrap! (map-get? loans loan-id) err-not-found))
      (borrower (get borrower loan-data))
      (member-data (unwrap! (map-get? members borrower) err-not-found))
      (new-payment-id (+ (var-get payment-id-nonce) u1))
      (remaining-balance (get balance-remaining loan-data))
      (interest-portion (/ (* amount u30) u100))
      (principal-portion (- amount interest-portion))
    )
    (asserts! (is-eq tx-sender borrower) err-unauthorized)
    (asserts! (is-eq (get status loan-data) "active") err-loan-not-active)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get balance member-data) amount) err-insufficient-balance)
    (asserts! (<= amount remaining-balance) err-invalid-amount)
    
    (let
      (
        (new-balance (- remaining-balance amount))
        (new-status (if (is-eq new-balance u0) "paid" "active"))
      )
      (map-set payments new-payment-id {
        loan-id: loan-id,
        borrower: borrower,
        amount: amount,
        payment-date: block-height,
        principal-amount: principal-portion,
        interest-amount: interest-portion
      })
      
      (map-set loans loan-id
        (merge loan-data {
          balance-remaining: new-balance,
          last-payment-date: block-height,
          payments-made: (+ (get payments-made loan-data) u1),
          status: new-status
        })
      )
      
      (map-set members borrower
        (merge member-data {
          balance: (- (get balance member-data) amount),
          total-repaid: (+ (get total-repaid member-data) amount),
          active-loans: (if (is-eq new-status "paid") 
            (- (get active-loans member-data) u1)
            (get active-loans member-data)
          )
        })
      )
      
      (var-set payment-id-nonce new-payment-id)
      (var-set total-loans-outstanding (- (var-get total-loans-outstanding) amount))
      (var-set dividend-pool (+ (var-get dividend-pool) interest-portion))
      (ok new-payment-id)
    )
  )
)

(define-public (distribute-dividends (period uint))
  (let
    (
      (pool-amount (var-get dividend-pool))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> pool-amount u0) err-invalid-amount)
    (var-set dividend-pool u0)
    (ok pool-amount)
  )
)

(define-public (claim-dividend (period uint))
  (let
    (
      (member tx-sender)
      (member-data (unwrap! (map-get? members member) err-not-found))
      (dividend-data (map-get? dividend-history { member: member, period: period }))
    )
    (asserts! (is-some dividend-data) err-not-found)
    (ok true)
  )
)

(define-public (update-credit-score (member principal) (new-score uint))
  (let
    (
      (member-data (unwrap! (map-get? members member) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set members member
      (merge member-data { credit-score: new-score })
    ))
  )
)

(define-public (withdraw-funds (amount uint))
  (let
    (
      (member tx-sender)
      (member-data (unwrap! (map-get? members member) err-not-found))
      (current-balance (get balance member-data))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= current-balance amount) err-insufficient-balance)
    (asserts! (is-eq (get active-loans member-data) u0) err-loan-not-active)
    
    (ok (map-set members member
      (merge member-data { balance: (- current-balance amount) })
    ))
  )
)


;; title: loan-servicer
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

