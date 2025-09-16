;; Risk Pool Manager Contract
;; Creates and manages insurance pools for different risk categories,
;; handles premium collection and pool capitalization, manages risk assessment 
;; using oracle data feeds, and calculates coverage limits and pricing

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_POOL_NOT_FOUND (err u101))
(define-constant ERR_INSUFFICIENT_FUNDS (err u102))
(define-constant ERR_INVALID_PARAMETERS (err u103))
(define-constant ERR_POOL_FULL (err u104))
(define-constant ERR_MEMBER_EXISTS (err u105))
(define-constant ERR_MEMBER_NOT_FOUND (err u106))
(define-constant ERR_POOL_INACTIVE (err u107))
(define-constant ERR_MINIMUM_PREMIUM (err u108))

;; Data Variables
(define-data-var pool-counter uint u0)
(define-data-var oracle-fee uint u1000) ;; 0.001 STX
(define-data-var platform-fee-rate uint u250) ;; 2.5%

;; Pool status constants
(define-constant POOL_ACTIVE u1)
(define-constant POOL_SUSPENDED u2)
(define-constant POOL_CLOSED u3)

;; Data Maps
(define-map insurance-pools uint {
    name: (string-ascii 64),
    creator: principal,
    min-pool-size: uint,
    current-pool-size: uint,
    max-members: uint,
    current-members: uint,
    coverage-period: uint,
    premium-rate: uint,
    risk-category: (string-ascii 32),
    oracle-data-source: (string-ascii 128),
    created-at: uint,
    status: uint,
    total-premiums-collected: uint,
    total-claims-paid: uint,
    reserve-ratio: uint
})

(define-map pool-members {pool-id: uint, member: principal} {
    coverage-amount: uint,
    premium-paid: uint,
    join-date: uint,
    last-premium-payment: uint,
    claim-count: uint,
    status: uint
})

(define-map member-pools principal (list 50 uint))

(define-map pool-treasury uint uint)

(define-map oracle-data {pool-id: uint, data-type: (string-ascii 32)} {
    value: uint,
    timestamp: uint,
    source: (string-ascii 64),
    reliability-score: uint
})

(define-map risk-assessments uint {
    risk-score: uint,
    premium-multiplier: uint,
    max-coverage: uint,
    last-updated: uint
})

;; Read-only functions

;; Get pool information
(define-read-only (get-pool-info (pool-id uint))
    (map-get? insurance-pools pool-id)
)

;; Get member information for a specific pool
(define-read-only (get-member-info (pool-id uint) (member principal))
    (map-get? pool-members {pool-id: pool-id, member: member})
)

;; Get pool treasury balance
(define-read-only (get-pool-treasury (pool-id uint))
    (default-to u0 (map-get? pool-treasury pool-id))
)

;; Get member's pool list
(define-read-only (get-member-pools (member principal))
    (default-to (list) (map-get? member-pools member))
)

;; Calculate premium amount based on coverage
(define-read-only (calculate-premium (pool-id uint) (coverage-amount uint))
    (match (map-get? insurance-pools pool-id)
        pool-data (let (
            (base-premium (* coverage-amount (get premium-rate pool-data)))
            (risk-multiplier (get-risk-multiplier pool-id))
        )
        (ok (/ (* base-premium risk-multiplier) u10000)))
        (err ERR_POOL_NOT_FOUND)
    )
)

;; Get risk multiplier for pool
(define-read-only (get-risk-multiplier (pool-id uint))
    (match (map-get? risk-assessments pool-id)
        assessment (get premium-multiplier assessment)
        u10000 ;; Default 1.0x multiplier
    )
)

;; Get oracle data
(define-read-only (get-oracle-data (pool-id uint) (data-type (string-ascii 32)))
    (map-get? oracle-data {pool-id: pool-id, data-type: data-type})
)

;; Check if pool is active
(define-read-only (is-pool-active (pool-id uint))
    (match (map-get? insurance-pools pool-id)
        pool-data (is-eq (get status pool-data) POOL_ACTIVE)
        false
    )
)

;; Public functions

;; Create new insurance pool
(define-public (create-pool 
    (name (string-ascii 64))
    (min-pool-size uint)
    (max-members uint)
    (coverage-period uint)
    (premium-rate uint)
    (risk-category (string-ascii 32))
    (oracle-data-source (string-ascii 128))
)
    (let (
        (new-pool-id (+ (var-get pool-counter) u1))
    )
    (asserts! (and 
        (> min-pool-size u0)
        (> max-members u0)
        (> coverage-period u0)
        (> premium-rate u0)
    ) ERR_INVALID_PARAMETERS)
    
    (map-set insurance-pools new-pool-id {
        name: name,
        creator: tx-sender,
        min-pool-size: min-pool-size,
        current-pool-size: u0,
        max-members: max-members,
        current-members: u0,
        coverage-period: coverage-period,
        premium-rate: premium-rate,
        risk-category: risk-category,
        oracle-data-source: oracle-data-source,
        created-at: block-height,
        status: POOL_ACTIVE,
        total-premiums-collected: u0,
        total-claims-paid: u0,
        reserve-ratio: u2000 ;; 20% reserve ratio
    })
    
    (map-set pool-treasury new-pool-id u0)
    (var-set pool-counter new-pool-id)
    (ok new-pool-id)
    )
)

;; Join insurance pool
(define-public (join-pool (pool-id uint) (coverage-amount uint))
    (let (
        (pool-data (unwrap! (map-get? insurance-pools pool-id) ERR_POOL_NOT_FOUND))
        (premium-amount (unwrap! (calculate-premium pool-id coverage-amount) ERR_INVALID_PARAMETERS))
        (platform-fee (/ (* premium-amount (var-get platform-fee-rate)) u10000))
        (pool-contribution (- premium-amount platform-fee))
        (current-treasury (get-pool-treasury pool-id))
        (member-key {pool-id: pool-id, member: tx-sender})
        (current-pools (get-member-pools tx-sender))
    )
    
    ;; Validate pool is active and not full
    (asserts! (is-eq (get status pool-data) POOL_ACTIVE) ERR_POOL_INACTIVE)
    (asserts! (< (get current-members pool-data) (get max-members pool-data)) ERR_POOL_FULL)
    (asserts! (is-none (map-get? pool-members member-key)) ERR_MEMBER_EXISTS)
    (asserts! (>= coverage-amount u100000) ERR_MINIMUM_PREMIUM) ;; Minimum 0.1 STX coverage
    
    ;; Transfer premium payment
    (try! (stx-transfer? premium-amount tx-sender (as-contract tx-sender)))
    
    ;; Add member to pool
    (map-set pool-members member-key {
        coverage-amount: coverage-amount,
        premium-paid: premium-amount,
        join-date: block-height,
        last-premium-payment: block-height,
        claim-count: u0,
        status: POOL_ACTIVE
    })
    
    ;; Update pool data
    (map-set insurance-pools pool-id (merge pool-data {
        current-pool-size: (+ (get current-pool-size pool-data) pool-contribution),
        current-members: (+ (get current-members pool-data) u1),
        total-premiums-collected: (+ (get total-premiums-collected pool-data) premium-amount)
    }))
    
    ;; Update pool treasury
    (map-set pool-treasury pool-id (+ current-treasury pool-contribution))
    
    ;; Update member's pool list
    (map-set member-pools tx-sender 
        (unwrap! (as-max-len? (append current-pools pool-id) u50) ERR_POOL_FULL))
    
    (ok {pool-id: pool-id, premium-paid: premium-amount, coverage-amount: coverage-amount})
    )
)

;; Pay premium for existing membership
(define-public (pay-premium (pool-id uint))
    (let (
        (pool-data (unwrap! (map-get? insurance-pools pool-id) ERR_POOL_NOT_FOUND))
        (member-key {pool-id: pool-id, member: tx-sender})
        (member-data (unwrap! (map-get? pool-members member-key) ERR_MEMBER_NOT_FOUND))
        (premium-amount (unwrap! (calculate-premium pool-id (get coverage-amount member-data)) ERR_INVALID_PARAMETERS))
        (platform-fee (/ (* premium-amount (var-get platform-fee-rate)) u10000))
        (pool-contribution (- premium-amount platform-fee))
        (current-treasury (get-pool-treasury pool-id))
    )
    
    (asserts! (is-eq (get status pool-data) POOL_ACTIVE) ERR_POOL_INACTIVE)
    
    ;; Transfer premium payment
    (try! (stx-transfer? premium-amount tx-sender (as-contract tx-sender)))
    
    ;; Update member data
    (map-set pool-members member-key (merge member-data {
        premium-paid: (+ (get premium-paid member-data) premium-amount),
        last-premium-payment: block-height
    }))
    
    ;; Update pool data
    (map-set insurance-pools pool-id (merge pool-data {
        current-pool-size: (+ (get current-pool-size pool-data) pool-contribution),
        total-premiums-collected: (+ (get total-premiums-collected pool-data) premium-amount)
    }))
    
    ;; Update pool treasury
    (map-set pool-treasury pool-id (+ current-treasury pool-contribution))
    
    (ok premium-amount)
    )
)

;; Update oracle data (can be called by authorized oracles)
(define-public (update-oracle-data 
    (pool-id uint) 
    (data-type (string-ascii 32))
    (value uint)
    (source (string-ascii 64))
    (reliability-score uint)
)
    (begin
        ;; For now, allow anyone to update oracle data
        ;; In production, this should be restricted to authorized oracles
        (map-set oracle-data {pool-id: pool-id, data-type: data-type} {
            value: value,
            timestamp: block-height,
            source: source,
            reliability-score: reliability-score
        })
        
        ;; Update risk assessment if needed
        (unwrap-panic (update-risk-assessment pool-id))
        
        (ok true)
    )
)

;; Update risk assessment based on oracle data
(define-public (update-risk-assessment (pool-id uint))
    (let (
        (weather-data (get-oracle-data pool-id "weather"))
        (market-data (get-oracle-data pool-id "market"))
        (base-risk-score u5000) ;; Base 50% risk score
    )
    
    ;; Simple risk calculation based on available oracle data
    (let (
        (risk-score (if (is-some weather-data)
            (+ base-risk-score (/ (default-to u0 (get value weather-data)) u100))
            base-risk-score
        ))
        (premium-multiplier (if (> risk-score u7500) u15000 u10000)) ;; 1.5x if high risk
        (max-coverage (if (> risk-score u7500) u10000000 u50000000)) ;; Lower max if high risk
    )
    
    (map-set risk-assessments pool-id {
        risk-score: risk-score,
        premium-multiplier: premium-multiplier,
        max-coverage: max-coverage,
        last-updated: block-height
    })
    
    (ok risk-score)
    )
    )
)

;; Administrative functions (restricted to contract owner)

;; Suspend pool
(define-public (suspend-pool (pool-id uint))
    (let (
        (pool-data (unwrap! (map-get? insurance-pools pool-id) ERR_POOL_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    (map-set insurance-pools pool-id (merge pool-data {status: POOL_SUSPENDED}))
    (ok true)
    )
)

;; Set platform fee rate
(define-public (set-platform-fee-rate (new-rate uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (<= new-rate u1000) ERR_INVALID_PARAMETERS) ;; Max 10%
        (var-set platform-fee-rate new-rate)
        (ok true)
    )
)

;; Emergency fund withdrawal (only contract owner)
(define-public (emergency-withdraw (amount uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (try! (as-contract (stx-transfer? amount tx-sender CONTRACT_OWNER)))
        (ok true)
    )
)
