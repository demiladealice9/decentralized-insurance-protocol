;; Claim Processor Contract
;; Automates claim verification using parametric triggers and oracle data,
;; manages community voting for subjective claim assessments, processes automatic payouts
;; based on predefined conditions, and handles dispute resolution

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_CLAIM_NOT_FOUND (err u201))
(define-constant ERR_INVALID_CLAIM (err u202))
(define-constant ERR_CLAIM_EXPIRED (err u203))
(define-constant ERR_ALREADY_VOTED (err u204))
(define-constant ERR_INSUFFICIENT_FUNDS (err u205))
(define-constant ERR_CLAIM_ALREADY_PROCESSED (err u206))
(define-constant ERR_VOTING_PERIOD_ACTIVE (err u207))
(define-constant ERR_INVALID_AMOUNT (err u208))
(define-constant ERR_NOT_POOL_MEMBER (err u209))

;; Data Variables
(define-data-var claim-counter uint u0)
(define-data-var voting-period uint u144) ;; ~24 hours in blocks
(define-data-var min-votes-required uint u3)
(define-data-var consensus-threshold uint u6000) ;; 60%

;; Claim status constants
(define-constant CLAIM_PENDING u1)
(define-constant CLAIM_UNDER_REVIEW u2)
(define-constant CLAIM_APPROVED u3)
(define-constant CLAIM_REJECTED u4)
(define-constant CLAIM_DISPUTED u5)
(define-constant CLAIM_PAID u6)

;; Claim types
(define-constant PARAMETRIC_CLAIM u1)
(define-constant SUBJECTIVE_CLAIM u2)
(define-constant EMERGENCY_CLAIM u3)

;; Data Maps
(define-map insurance-claims uint {
    claimant: principal,
    pool-id: uint,
    claim-type: uint,
    amount: uint,
    description: (string-ascii 256),
    evidence-hash: (buff 32),
    filed-at: uint,
    status: uint,
    parametric-trigger: (optional (string-ascii 64)),
    oracle-verification: bool,
    community-votes-for: uint,
    community-votes-against: uint,
    total-voters: uint,
    payout-amount: uint,
    processed-at: (optional uint)
})

(define-map claim-votes {claim-id: uint, voter: principal} {
    vote: bool, ;; true for approve, false for reject
    voted-at: uint,
    stake-amount: uint
})

(define-map voter-stakes principal uint)

(define-map parametric-triggers {pool-id: uint, trigger-type: (string-ascii 32)} {
    condition: (string-ascii 128),
    threshold: uint,
    operator: (string-ascii 8), ;; >, <, =, >=, <=
    auto-payout: bool,
    max-payout: uint
})

(define-map dispute-records uint {
    disputer: principal,
    reason: (string-ascii 256),
    disputed-at: uint,
    arbitrator: (optional principal),
    resolution: (optional (string-ascii 256)),
    resolved-at: (optional uint)
})

(define-map emergency-procedures uint {
    activated-by: principal,
    reason: (string-ascii 128),
    activated-at: uint,
    claims-affected: (list 50 uint),
    resolution-deadline: uint
})

;; Read-only functions

;; Get claim information
(define-read-only (get-claim-info (claim-id uint))
    (map-get? insurance-claims claim-id)
)

;; Get claim vote information
(define-read-only (get-vote-info (claim-id uint) (voter principal))
    (map-get? claim-votes {claim-id: claim-id, voter: voter})
)

;; Get parametric trigger configuration
(define-read-only (get-parametric-trigger (pool-id uint) (trigger-type (string-ascii 32)))
    (map-get? parametric-triggers {pool-id: pool-id, trigger-type: trigger-type})
)

;; Check if claim voting period is active
(define-read-only (is-voting-active (claim-id uint))
    (match (map-get? insurance-claims claim-id)
        claim-data (let (
            (time-elapsed (- block-height (get filed-at claim-data)))
        )
        (and 
            (< time-elapsed (var-get voting-period))
            (is-eq (get status claim-data) CLAIM_UNDER_REVIEW)
        ))
        false
    )
)

;; Calculate voting result
(define-read-only (get-voting-result (claim-id uint))
    (match (map-get? insurance-claims claim-id)
        claim-data (let (
            (votes-for (get community-votes-for claim-data))
            (votes-against (get community-votes-against claim-data))
            (total-votes (+ votes-for votes-against))
        )
        (if (> total-votes u0)
            (some {
                approval-rate: (/ (* votes-for u10000) total-votes),
                total-votes: total-votes,
                recommended-action: (>= (/ (* votes-for u10000) total-votes) (var-get consensus-threshold))
            })
            none
        ))
        none
    )
)

;; Check if address has sufficient stake to vote
(define-read-only (can-vote (voter principal) (required-stake uint))
    (>= (default-to u0 (map-get? voter-stakes voter)) required-stake)
)

;; Public functions

;; File a parametric insurance claim
(define-public (file-parametric-claim 
    (pool-id uint)
    (amount uint)
    (trigger-type (string-ascii 32))
    (description (string-ascii 256))
    (evidence-hash (buff 32))
)
    (let (
        (new-claim-id (+ (var-get claim-counter) u1))
    )
    
    ;; Validate claim parameters
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Create claim record
    (map-set insurance-claims new-claim-id {
        claimant: tx-sender,
        pool-id: pool-id,
        claim-type: PARAMETRIC_CLAIM,
        amount: amount,
        description: description,
        evidence-hash: evidence-hash,
        filed-at: block-height,
        status: CLAIM_PENDING,
        parametric-trigger: (some trigger-type),
        oracle-verification: false,
        community-votes-for: u0,
        community-votes-against: u0,
        total-voters: u0,
        payout-amount: u0,
        processed-at: none
    })
    
    (var-set claim-counter new-claim-id)
    (ok new-claim-id)
    )
)

;; File a subjective insurance claim
(define-public (file-subjective-claim 
    (pool-id uint)
    (amount uint)
    (description (string-ascii 256))
    (evidence-hash (buff 32))
)
    (let (
        (new-claim-id (+ (var-get claim-counter) u1))
    )
    
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Create claim record - subjective claims go to community review
    (map-set insurance-claims new-claim-id {
        claimant: tx-sender,
        pool-id: pool-id,
        claim-type: SUBJECTIVE_CLAIM,
        amount: amount,
        description: description,
        evidence-hash: evidence-hash,
        filed-at: block-height,
        status: CLAIM_UNDER_REVIEW,
        parametric-trigger: none,
        oracle-verification: false,
        community-votes-for: u0,
        community-votes-against: u0,
        total-voters: u0,
        payout-amount: u0,
        processed-at: none
    })
    
    (var-set claim-counter new-claim-id)
    (ok new-claim-id)
    )
)

;; Vote on subjective claim
(define-public (vote-on-claim (claim-id uint) (approve bool) (stake-amount uint))
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
        (voter-key {claim-id: claim-id, voter: tx-sender})
        (current-stake (default-to u0 (map-get? voter-stakes tx-sender)))
    )
    
    ;; Validate voting conditions
    (asserts! (is-voting-active claim-id) ERR_VOTING_PERIOD_ACTIVE)
    (asserts! (is-none (map-get? claim-votes voter-key)) ERR_ALREADY_VOTED)
    (asserts! (>= current-stake stake-amount) ERR_INSUFFICIENT_FUNDS)
    (asserts! (> stake-amount u0) ERR_INVALID_AMOUNT)
    
    ;; Record vote
    (map-set claim-votes voter-key {
        vote: approve,
        voted-at: block-height,
        stake-amount: stake-amount
    })
    
    ;; Update claim vote counts
    (map-set insurance-claims claim-id (merge claim-data {
        community-votes-for: (if approve 
            (+ (get community-votes-for claim-data) stake-amount)
            (get community-votes-for claim-data)),
        community-votes-against: (if approve 
            (get community-votes-against claim-data)
            (+ (get community-votes-against claim-data) stake-amount)),
        total-voters: (+ (get total-voters claim-data) u1)
    }))
    
    ;; Lock voter's stake
    (map-set voter-stakes tx-sender (- current-stake stake-amount))
    
    (ok true)
    )
)

;; Process subjective claim after voting period
(define-public (process-subjective-claim (claim-id uint))
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
        (voting-result (unwrap! (get-voting-result claim-id) ERR_VOTING_PERIOD_ACTIVE))
    )
    
    ;; Validate claim can be processed
    (asserts! (not (is-voting-active claim-id)) ERR_VOTING_PERIOD_ACTIVE)
    (asserts! (is-eq (get status claim-data) CLAIM_UNDER_REVIEW) ERR_CLAIM_ALREADY_PROCESSED)
    (asserts! (>= (get total-votes voting-result) (var-get min-votes-required)) ERR_INSUFFICIENT_FUNDS)
    
    ;; Determine claim approval
    (let (
        (approved (get recommended-action voting-result))
        (payout (if approved (get amount claim-data) u0))
        (new-status (if approved CLAIM_APPROVED CLAIM_REJECTED))
    )
    
    ;; Update claim status
    (map-set insurance-claims claim-id (merge claim-data {
        status: new-status,
        payout-amount: payout,
        processed-at: (some block-height)
    }))
    
    ;; Process payout if approved
    (if approved
        (unwrap-panic (process-payout claim-id payout))
        u0
    )
    
    (ok approved)
    )
    )
)

;; Verify parametric claim using oracle data
(define-public (verify-parametric-claim (claim-id uint))
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
        (pool-id (get pool-id claim-data))
        (trigger-type (unwrap! (get parametric-trigger claim-data) ERR_INVALID_CLAIM))
    )
    
    ;; This is a simplified oracle verification
    ;; In production, this would integrate with actual oracle services
    (let (
        (oracle-verified true) ;; Placeholder - would check actual oracle data
        (new-status (if oracle-verified CLAIM_APPROVED CLAIM_REJECTED))
        (payout (if oracle-verified (get amount claim-data) u0))
    )
    
    ;; Update claim with verification result
    (map-set insurance-claims claim-id (merge claim-data {
        status: new-status,
        oracle-verification: oracle-verified,
        payout-amount: payout,
        processed-at: (some block-height)
    }))
    
    ;; Process payout if verified
    (if oracle-verified
        (unwrap-panic (process-payout claim-id payout))
        u0
    )
    
    (ok oracle-verified)
    )
    )
)

;; Process payout to claimant
(define-public (process-payout (claim-id uint) (amount uint))
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
        (claimant (get claimant claim-data))
    )
    
    ;; Validate payout
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (or 
        (is-eq (get status claim-data) CLAIM_APPROVED)
        (is-eq tx-sender CONTRACT_OWNER)
    ) ERR_UNAUTHORIZED)
    
    ;; Transfer payout from contract to claimant
    (try! (as-contract (stx-transfer? amount tx-sender claimant)))
    
    ;; Update claim status
    (map-set insurance-claims claim-id (merge claim-data {
        status: CLAIM_PAID
    }))
    
    (ok amount)
    )
)

;; File dispute for claim decision
(define-public (file-dispute 
    (claim-id uint) 
    (reason (string-ascii 256))
)
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
    )
    
    ;; Validate dispute conditions
    (asserts! (or 
        (is-eq (get status claim-data) CLAIM_APPROVED)
        (is-eq (get status claim-data) CLAIM_REJECTED)
    ) ERR_INVALID_CLAIM)
    
    ;; Create dispute record
    (map-set dispute-records claim-id {
        disputer: tx-sender,
        reason: reason,
        disputed-at: block-height,
        arbitrator: none,
        resolution: none,
        resolved-at: none
    })
    
    ;; Update claim status
    (map-set insurance-claims claim-id (merge claim-data {
        status: CLAIM_DISPUTED
    }))
    
    (ok true)
    )
)

;; Set up parametric trigger
(define-public (configure-parametric-trigger 
    (pool-id uint)
    (trigger-type (string-ascii 32))
    (condition (string-ascii 128))
    (threshold uint)
    (operator (string-ascii 8))
    (auto-payout bool)
    (max-payout uint)
)
    (begin
        ;; For simplicity, allow anyone to configure triggers
        ;; In production, this should be restricted to pool managers
        (map-set parametric-triggers {pool-id: pool-id, trigger-type: trigger-type} {
            condition: condition,
            threshold: threshold,
            operator: operator,
            auto-payout: auto-payout,
            max-payout: max-payout
        })
        (ok true)
    )
)

;; Stake tokens for voting
(define-public (stake-for-voting (amount uint))
    (let (
        (current-stake (default-to u0 (map-get? voter-stakes tx-sender)))
    )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update voter stake
    (map-set voter-stakes tx-sender (+ current-stake amount))
    (ok (+ current-stake amount))
    )
)

;; Withdraw voting stake
(define-public (withdraw-stake (amount uint))
    (let (
        (current-stake (default-to u0 (map-get? voter-stakes tx-sender)))
    )
    (asserts! (>= current-stake amount) ERR_INSUFFICIENT_FUNDS)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer stake back to user
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    ;; Update voter stake
    (map-set voter-stakes tx-sender (- current-stake amount))
    (ok (- current-stake amount))
    )
)

;; Administrative functions

;; Set voting parameters
(define-public (set-voting-parameters (period uint) (min-votes uint) (threshold uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (and (> period u0) (> min-votes u0) (<= threshold u10000)) ERR_INVALID_CLAIM)
        
        (var-set voting-period period)
        (var-set min-votes-required min-votes)
        (var-set consensus-threshold threshold)
        (ok true)
    )
)

;; Emergency claim processing
(define-public (emergency-process-claim (claim-id uint) (approved bool))
    (let (
        (claim-data (unwrap! (map-get? insurance-claims claim-id) ERR_CLAIM_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    (let (
        (new-status (if approved CLAIM_APPROVED CLAIM_REJECTED))
        (payout (if approved (get amount claim-data) u0))
    )
    
    (map-set insurance-claims claim-id (merge claim-data {
        status: new-status,
        payout-amount: payout,
        processed-at: (some block-height)
    }))
    
    (if approved
        (unwrap-panic (process-payout claim-id payout))
        u0
    )
    
    (ok approved)
    )
    )
)
