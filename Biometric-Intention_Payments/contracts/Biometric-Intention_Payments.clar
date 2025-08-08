;; Biometric Intention Payments Smart Contract
;; This contract enables secure payments authenticated via biometric data

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u401))
(define-constant ERR_PAYMENT_NOT_FOUND (err u404))
(define-constant ERR_INSUFFICIENT_BALANCE (err u402))
(define-constant ERR_PAYMENT_EXPIRED (err u408))
(define-constant ERR_PAYMENT_ALREADY_EXECUTED (err u409))
(define-constant ERR_INVALID_BIOMETRIC_HASH (err u400))
(define-constant ERR_BIOMETRIC_MISMATCH (err u403))
(define-constant MIN_PAYMENT_AMOUNT u1000) ;; Minimum 0.001 STX
(define-constant MAX_EXPIRY_DURATION u144) ;; Maximum duration in abstract time units

;; Data Variables
(define-data-var next-payment-id uint u1)
(define-data-var contract-paused bool false)
(define-data-var current-time uint u0) ;; Internal time counter

;; Data Maps
(define-map payment-intentions
    uint ;; payment-id
    {
        payer: principal,
        recipient: principal,
        amount: uint,
        biometric-hash: (buff 32), ;; SHA256 of biometric template
        creation-time: uint,
        expiry-time: uint,
        executed: bool,
        memo: (string-ascii 128)
    }
)

(define-map user-biometric-templates
    principal ;; user
    {
        template-hash: (buff 32),
        registration-time: uint,
        active: bool
    }
)

(define-map authorized-validators
    principal ;; validator address
    bool
)

;; Time management functions
(define-private (get-current-time)
    (var-get current-time)
)

(define-private (increment-time)
    (var-set current-time (+ (var-get current-time) u1))
)

;; Events
(define-private (emit-payment-created (payment-id uint) (payer principal) (recipient principal) (amount uint))
    (begin
        (increment-time)
        (print {
            event: "payment-intention-created",
            payment-id: payment-id,
            payer: payer,
            recipient: recipient,
            amount: amount,
            timestamp: (get-current-time)
        })
    )
)

(define-private (emit-payment-executed (payment-id uint) (executor principal))
    (begin
        (increment-time)
        (print {
            event: "payment-executed",
            payment-id: payment-id,
            executor: executor,
            timestamp: (get-current-time)
        })
    )
)

;; Authorization functions
(define-public (add-validator (validator principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (map-set authorized-validators validator true)
        (increment-time)
        (ok true)
    )
)

(define-public (remove-validator (validator principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (map-delete authorized-validators validator)
        (increment-time)
        (ok true)
    )
)

(define-read-only (is-validator (validator principal))
    (default-to false (map-get? authorized-validators validator))
)

;; Biometric template management
(define-public (register-biometric-template (template-hash (buff 32)))
    (begin
        (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
        (asserts! (> (len template-hash) u0) ERR_INVALID_BIOMETRIC_HASH)
        
        (increment-time)
        
        (map-set user-biometric-templates tx-sender {
            template-hash: template-hash,
            registration-time: (get-current-time),
            active: true
        })
        
        (print {
            event: "biometric-template-registered",
            user: tx-sender,
            timestamp: (get-current-time)
        })
        
        (ok true)
    )
)

(define-public (deactivate-biometric-template)
    (begin
        (asserts! (is-some (map-get? user-biometric-templates tx-sender)) ERR_NOT_AUTHORIZED)
        
        (increment-time)
        
        (map-set user-biometric-templates tx-sender
            (merge 
                (unwrap-panic (map-get? user-biometric-templates tx-sender))
                { active: false }
            )
        )
        
        (print {
            event: "biometric-template-deactivated",
            user: tx-sender,
            timestamp: (get-current-time)
        })
        
        (ok true)
    )
)

;; Payment intention creation
(define-public (create-payment-intention 
    (recipient principal) 
    (amount uint) 
    (biometric-hash (buff 32))
    (expiry-duration uint)
    (memo (string-ascii 128)))
    (let
        (
            (payment-id (var-get next-payment-id))
            (current-time-val (get-current-time))
            (expiry-time (+ current-time-val expiry-duration))
        )
        
        ;; Validation
        (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
        (asserts! (>= amount MIN_PAYMENT_AMOUNT) ERR_INSUFFICIENT_BALANCE)
        (asserts! (<= expiry-duration MAX_EXPIRY_DURATION) ERR_PAYMENT_EXPIRED)
        (asserts! (> (len biometric-hash) u0) ERR_INVALID_BIOMETRIC_HASH)
        (asserts! (>= (stx-get-balance tx-sender) amount) ERR_INSUFFICIENT_BALANCE)
        
        ;; Verify user has registered biometric template
        (let
            (
                (user-template (map-get? user-biometric-templates tx-sender))
            )
            (asserts! (is-some user-template) ERR_NOT_AUTHORIZED)
            (asserts! (get active (unwrap-panic user-template)) ERR_NOT_AUTHORIZED)
        )
        
        ;; Lock the payment amount
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (increment-time)
        
        ;; Store payment intention
        (map-set payment-intentions payment-id {
            payer: tx-sender,
            recipient: recipient,
            amount: amount,
            biometric-hash: biometric-hash,
            creation-time: (get-current-time),
            expiry-time: expiry-time,
            executed: false,
            memo: memo
        })
        
        ;; Update next payment ID
        (var-set next-payment-id (+ payment-id u1))
        
        ;; Emit event
        (emit-payment-created payment-id tx-sender recipient amount)
        
        (ok payment-id)
    )
)

;; Execute payment with biometric validation
(define-public (execute-payment 
    (payment-id uint) 
    (biometric-proof (buff 32)) 
    (validator-signature (buff 65)))
    (let
        (
            (payment-data (unwrap! (map-get? payment-intentions payment-id) ERR_PAYMENT_NOT_FOUND))
            (payer (get payer payment-data))
            (recipient (get recipient payment-data))
            (amount (get amount payment-data))
            (stored-biometric-hash (get biometric-hash payment-data))
            (expiry-time (get expiry-time payment-data))
            (executed (get executed payment-data))
            (current-time-val (get-current-time))
        )
        
        ;; Validation checks
        (asserts! (not executed) ERR_PAYMENT_ALREADY_EXECUTED)
        (asserts! (<= current-time-val expiry-time) ERR_PAYMENT_EXPIRED)
        (asserts! (is-validator tx-sender) ERR_NOT_AUTHORIZED)
        
        ;; Verify biometric proof matches stored hash
        (asserts! (is-eq biometric-proof stored-biometric-hash) ERR_BIOMETRIC_MISMATCH)
        
        ;; Execute the payment
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        
        (increment-time)
        
        ;; Mark as executed
        (map-set payment-intentions payment-id
            (merge payment-data { executed: true })
        )
        
        ;; Emit event
        (emit-payment-executed payment-id tx-sender)
        
        (ok true)
    )
)

;; Cancel payment intention (only by payer before expiry)
(define-public (cancel-payment-intention (payment-id uint))
    (let
        (
            (payment-data (unwrap! (map-get? payment-intentions payment-id) ERR_PAYMENT_NOT_FOUND))
            (payer (get payer payment-data))
            (amount (get amount payment-data))
            (executed (get executed payment-data))
        )
        
        ;; Only payer can cancel
        (asserts! (is-eq tx-sender payer) ERR_NOT_AUTHORIZED)
        (asserts! (not executed) ERR_PAYMENT_ALREADY_EXECUTED)
        
        ;; Refund the locked amount
        (try! (as-contract (stx-transfer? amount tx-sender payer)))
        
        (increment-time)
        
        ;; Mark as executed to prevent double-spending
        (map-set payment-intentions payment-id
            (merge payment-data { executed: true })
        )
        
        (print {
            event: "payment-intention-cancelled",
            payment-id: payment-id,
            payer: payer,
            timestamp: (get-current-time)
        })
        
        (ok true)
    )
)

;; Cleanup expired payments (anyone can call)
(define-public (cleanup-expired-payment (payment-id uint))
    (let
        (
            (payment-data (unwrap! (map-get? payment-intentions payment-id) ERR_PAYMENT_NOT_FOUND))
            (payer (get payer payment-data))
            (amount (get amount payment-data))
            (expiry-time (get expiry-time payment-data))
            (executed (get executed payment-data))
            (current-time-val (get-current-time))
        )
        
        ;; Check if payment is expired and not executed
        (asserts! (> current-time-val expiry-time) ERR_PAYMENT_EXPIRED)
        (asserts! (not executed) ERR_PAYMENT_ALREADY_EXECUTED)
        
        ;; Refund to payer
        (try! (as-contract (stx-transfer? amount tx-sender payer)))
        
        (increment-time)
        
        ;; Mark as executed
        (map-set payment-intentions payment-id
            (merge payment-data { executed: true })
        )
        
        (print {
            event: "expired-payment-cleaned",
            payment-id: payment-id,
            payer: payer,
            cleaner: tx-sender,
            timestamp: (get-current-time)
        })
        
        (ok true)
    )
)

;; Time advancement function (for testing and progression)
(define-public (advance-time (units uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (var-set current-time (+ (var-get current-time) units))
        (ok (var-get current-time))
    )
)

;; Read-only functions
(define-read-only (get-payment-intention (payment-id uint))
    (map-get? payment-intentions payment-id)
)

(define-read-only (get-user-biometric-template (user principal))
    (map-get? user-biometric-templates user)
)

(define-read-only (get-next-payment-id)
    (var-get next-payment-id)
)

(define-read-only (get-contract-time)
    (var-get current-time)
)

(define-read-only (is-payment-valid (payment-id uint))
    (match (map-get? payment-intentions payment-id)
        payment-data 
        (and 
            (not (get executed payment-data))
            (<= (get-current-time) (get expiry-time payment-data))
        )
        false
    )
)

;; Admin functions
(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (var-set contract-paused true)
        (increment-time)
        (ok true)
    )
)

(define-public (unpause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
        (var-set contract-paused false)
        (increment-time)
        (ok true)
    )
)

(define-read-only (get-contract-info)
    {
        owner: CONTRACT_OWNER,
        paused: (var-get contract-paused),
        next-payment-id: (var-get next-payment-id),
        current-time: (var-get current-time),
        min-payment-amount: MIN_PAYMENT_AMOUNT,
        max-expiry-duration: MAX_EXPIRY_DURATION
    }
)