;; Dynamic Royalty Distribution Engine
;; This contract manages dynamic royalty distributions for NFTs and digital assets

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-PERCENTAGE (err u101))
(define-constant ERR-RECIPIENT-NOT-FOUND (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-INVALID-AMOUNT (err u104))
(define-constant ERR-COLLECTION-NOT-FOUND (err u105))
(define-constant ERR-ALREADY-EXISTS (err u106))
(define-constant ERR-INVALID-TIER (err u107))

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Maximum percentage (10000 = 100.00%)
(define-constant MAX-PERCENTAGE u10000)

;; Global timestamp counter (incremented with each transaction)
(define-data-var global-timestamp uint u0)

;; Data structures

;; Royalty recipient information
(define-map royalty-recipients
  { collection-id: uint, recipient-id: uint }
  {
    address: principal,
    percentage: uint,
    tier: uint,
    is-active: bool,
    total-earned: uint
  }
)

;; Collection metadata and royalty settings
(define-map collections
  { collection-id: uint }
  {
    name: (string-ascii 64),
    creator: principal,
    total-royalty-rate: uint,
    base-royalty-rate: uint,
    performance-multiplier: uint,
    is-active: bool,
    total-volume: uint,
    total-distributed: uint
  }
)

;; Dynamic tier system for performance-based royalties
(define-map performance-tiers
  { tier: uint }
  {
    min-volume: uint,
    max-volume: uint,
    multiplier: uint,
    bonus-percentage: uint
  }
)

;; Revenue pools for each collection
(define-map revenue-pools
  { collection-id: uint }
  {
    available-balance: uint,
    pending-distribution: uint,
    last-distribution-timestamp: uint
  }
)

;; Distribution history
(define-map distribution-history
  { collection-id: uint, distribution-id: uint }
  {
    timestamp: uint,
    total-amount: uint,
    recipients-count: uint,
    average-payout: uint
  }
)

;; Track recipient count per collection
(define-map collection-recipient-count
  { collection-id: uint }
  { count: uint }
)

;; Counter for unique IDs
(define-data-var next-collection-id uint u1)
(define-data-var next-recipient-id uint u1)
(define-data-var next-distribution-id uint u1)

;; Helper function to increment global timestamp
(define-private (increment-timestamp)
  (let ((current-timestamp (var-get global-timestamp)))
    (var-set global-timestamp (+ current-timestamp u1))
    (+ current-timestamp u1)
  )
)

;; Administrative functions

;; Create a new collection with royalty settings
(define-public (create-collection 
  (name (string-ascii 64))
  (total-royalty-rate uint)
  (base-royalty-rate uint)
  (performance-multiplier uint))
  (let 
    (
      (collection-id (var-get next-collection-id))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= total-royalty-rate MAX-PERCENTAGE) ERR-INVALID-PERCENTAGE)
    (asserts! (<= base-royalty-rate total-royalty-rate) ERR-INVALID-PERCENTAGE)
    
    (map-set collections
      { collection-id: collection-id }
      {
        name: name,
        creator: tx-sender,
        total-royalty-rate: total-royalty-rate,
        base-royalty-rate: base-royalty-rate,
        performance-multiplier: performance-multiplier,
        is-active: true,
        total-volume: u0,
        total-distributed: u0
      }
    )
    
    (map-set revenue-pools
      { collection-id: collection-id }
      {
        available-balance: u0,
        pending-distribution: u0,
        last-distribution-timestamp: u0
      }
    )
    
    (map-set collection-recipient-count
      { collection-id: collection-id }
      { count: u0 }
    )
    
    (var-set next-collection-id (+ collection-id u1))
    (ok collection-id)
  )
)

;; Add a royalty recipient to a collection
(define-public (add-recipient 
  (collection-id uint)
  (recipient-address principal)
  (percentage uint)
  (tier uint))
  (let 
    (
      (recipient-id (var-get next-recipient-id))
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (current-count-data (default-to { count: u0 } (map-get? collection-recipient-count { collection-id: collection-id })))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get creator collection-data))) ERR-NOT-AUTHORIZED)
    (asserts! (<= percentage MAX-PERCENTAGE) ERR-INVALID-PERCENTAGE)
    (asserts! (<= tier u5) ERR-INVALID-TIER)
    
    (asserts! (is-none (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id })) ERR-ALREADY-EXISTS)
    
    (map-set royalty-recipients
      { collection-id: collection-id, recipient-id: recipient-id }
      {
        address: recipient-address,
        percentage: percentage,
        tier: tier,
        is-active: true,
        total-earned: u0
      }
    )
    
    (map-set collection-recipient-count
      { collection-id: collection-id }
      { count: (+ (get count current-count-data) u1) }
    )
    
    (var-set next-recipient-id (+ recipient-id u1))
    (ok recipient-id)
  )
)

;; Set performance tiers for dynamic royalty calculation
(define-public (set-performance-tier
  (tier uint)
  (min-volume uint)
  (max-volume uint)
  (multiplier uint)
  (bonus-percentage uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= tier u5) ERR-INVALID-TIER)
    (asserts! (<= bonus-percentage MAX-PERCENTAGE) ERR-INVALID-PERCENTAGE)
    
    (map-set performance-tiers
      { tier: tier }
      {
        min-volume: min-volume,
        max-volume: max-volume,
        multiplier: multiplier,
        bonus-percentage: bonus-percentage
      }
    )
    (ok true)
  )
)

;; Revenue and distribution functions

;; Deposit revenue to a collection's pool
(define-public (deposit-revenue (collection-id uint) (amount uint))
  (let 
    (
      (pool-data (unwrap! (map-get? revenue-pools { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
    )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update revenue pool
    (map-set revenue-pools
      { collection-id: collection-id }
      {
        available-balance: (+ (get available-balance pool-data) amount),
        pending-distribution: (get pending-distribution pool-data),
        last-distribution-timestamp: (get last-distribution-timestamp pool-data)
      }
    )
    
    ;; Update collection volume
    (map-set collections
      { collection-id: collection-id }
      (merge collection-data { total-volume: (+ (get total-volume collection-data) amount) })
    )
    
    (ok true)
  )
)

;; Calculate dynamic royalty rate based on performance
(define-private (calculate-dynamic-rate (collection-id uint) (base-rate uint))
  (let 
    (
      (collection-data (unwrap-panic (map-get? collections { collection-id: collection-id })))
      (volume (get total-volume collection-data))
      (tier-data (map-get? performance-tiers { tier: u1 }))
    )
    (match tier-data
      tier-info (if (and (>= volume (get min-volume tier-info)) 
                        (< volume (get max-volume tier-info)))
                   (+ base-rate (/ (* base-rate (get bonus-percentage tier-info)) MAX-PERCENTAGE))
                   base-rate)
      base-rate
    )
  )
)

;; Distribute royalties to all recipients of a collection
(define-public (distribute-royalties (collection-id uint))
  (let 
    (
      (pool-data (unwrap! (map-get? revenue-pools { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (available-amount (get available-balance pool-data))
      (distribution-id (var-get next-distribution-id))
      (current-timestamp (increment-timestamp))
      (recipient-count-data (default-to { count: u0 } (map-get? collection-recipient-count { collection-id: collection-id })))
      (recipients-count (get count recipient-count-data))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get creator collection-data))) ERR-NOT-AUTHORIZED)
    (asserts! (> available-amount u0) ERR-INSUFFICIENT-BALANCE)
    
    ;; Update pool to mark amount as pending distribution
    (map-set revenue-pools
      { collection-id: collection-id }
      {
        available-balance: u0,
        pending-distribution: available-amount,
        last-distribution-timestamp: current-timestamp
      }
    )
    
    ;; Calculate average payout
    (let ((average-payout (if (> recipients-count u0) (/ available-amount recipients-count) u0)))
      ;; Record distribution history
      (map-set distribution-history
        { collection-id: collection-id, distribution-id: distribution-id }
        {
          timestamp: current-timestamp,
          total-amount: available-amount,
          recipients-count: recipients-count,
          average-payout: average-payout
        }
      )
    )
    
    (var-set next-distribution-id (+ distribution-id u1))
    (ok distribution-id)
  )
)

;; Claim individual royalty payment
(define-public (claim-royalty (collection-id uint) (recipient-id uint))
  (let 
    (
      (recipient-data (unwrap! (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id }) ERR-RECIPIENT-NOT-FOUND))
      (pool-data (unwrap! (map-get? revenue-pools { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get address recipient-data)) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active recipient-data) ERR-NOT-AUTHORIZED)
    
    ;; Calculate payout amount based on percentage and available funds
    (let 
      (
        (payout-amount (/ (* (get pending-distribution pool-data) (get percentage recipient-data)) MAX-PERCENTAGE))
      )
      (asserts! (> payout-amount u0) ERR-INSUFFICIENT-BALANCE)
      
      ;; Transfer STX to recipient
      (try! (as-contract (stx-transfer? payout-amount tx-sender (get address recipient-data))))
      
      ;; Update recipient's total earned
      (map-set royalty-recipients
        { collection-id: collection-id, recipient-id: recipient-id }
        (merge recipient-data { total-earned: (+ (get total-earned recipient-data) payout-amount) })
      )
      
      ;; Update pool to reduce pending distribution
      (map-set revenue-pools
        { collection-id: collection-id }
        (merge pool-data { pending-distribution: (- (get pending-distribution pool-data) payout-amount) })
      )
      
      (ok payout-amount)
    )
  )
)

;; Batch claim for multiple recipients (gas efficient)
(define-public (batch-claim-royalties (collection-id uint) (recipient-ids (list 10 uint)))
  (let 
    (
      (pool-data (unwrap! (map-get? revenue-pools { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
    )
    (asserts! (> (get pending-distribution pool-data) u0) ERR-INSUFFICIENT-BALANCE)
    (ok (map process-single-claim recipient-ids))
  )
)

;; Helper function for batch claiming
(define-private (process-single-claim (recipient-id uint))
  (let 
    (
      ;; Note: This is a simplified version - in practice you'd need to pass collection-id
      (dummy-collection-id u1)
    )
    ;; This would call individual claim logic
    u0
  )
)

;; Query functions

;; Get collection information
(define-read-only (get-collection (collection-id uint))
  (map-get? collections { collection-id: collection-id })
)

;; Get recipient information
(define-read-only (get-recipient (collection-id uint) (recipient-id uint))
  (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id })
)

;; Get revenue pool status
(define-read-only (get-revenue-pool (collection-id uint))
  (map-get? revenue-pools { collection-id: collection-id })
)

;; Get performance tier information
(define-read-only (get-performance-tier (tier uint))
  (map-get? performance-tiers { tier: tier })
)

;; Get distribution history
(define-read-only (get-distribution-history (collection-id uint) (distribution-id uint))
  (map-get? distribution-history { collection-id: collection-id, distribution-id: distribution-id })
)

;; Get recipient count for a collection
(define-read-only (get-recipient-count (collection-id uint))
  (default-to { count: u0 } (map-get? collection-recipient-count { collection-id: collection-id }))
)

;; Calculate projected earnings for a recipient
(define-read-only (calculate-projected-earnings 
  (collection-id uint) 
  (recipient-id uint) 
  (projected-revenue uint))
  (match (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id })
    recipient-data (ok (/ (* projected-revenue (get percentage recipient-data)) MAX-PERCENTAGE))
    ERR-RECIPIENT-NOT-FOUND
  )
)

;; Get total earnings for all recipients in a collection
(define-read-only (get-collection-total-earnings (collection-id uint))
  (match (map-get? collections { collection-id: collection-id })
    collection-data (ok (get total-distributed collection-data))
    ERR-COLLECTION-NOT-FOUND
  )
)

;; Check if recipient is eligible for payout
(define-read-only (is-eligible-for-payout (collection-id uint) (recipient-id uint))
  (match (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id })
    recipient-data (and (get is-active recipient-data) 
                       (> (get percentage recipient-data) u0))
    false
  )
)

;; Administrative and emergency functions

;; Update recipient status (activate/deactivate)
(define-public (update-recipient-status 
  (collection-id uint) 
  (recipient-id uint) 
  (is-active bool))
  (let 
    (
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (recipient-data (unwrap! (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id }) ERR-RECIPIENT-NOT-FOUND))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get creator collection-data))) ERR-NOT-AUTHORIZED)
    
    (map-set royalty-recipients
      { collection-id: collection-id, recipient-id: recipient-id }
      (merge recipient-data { is-active: is-active })
    )
    (ok true)
  )
)

;; Update collection status
(define-public (update-collection-status (collection-id uint) (is-active bool))
  (let 
    (
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get creator collection-data))) ERR-NOT-AUTHORIZED)
    
    (map-set collections
      { collection-id: collection-id }
      (merge collection-data { is-active: is-active })
    )
    (ok true)
  )
)

;; Update recipient percentage
(define-public (update-recipient-percentage 
  (collection-id uint) 
  (recipient-id uint) 
  (new-percentage uint))
  (let 
    (
      (collection-data (unwrap! (map-get? collections { collection-id: collection-id }) ERR-COLLECTION-NOT-FOUND))
      (recipient-data (unwrap! (map-get? royalty-recipients { collection-id: collection-id, recipient-id: recipient-id }) ERR-RECIPIENT-NOT-FOUND))
    )
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER) (is-eq tx-sender (get creator collection-data))) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-percentage MAX-PERCENTAGE) ERR-INVALID-PERCENTAGE)
    
    (map-set royalty-recipients
      { collection-id: collection-id, recipient-id: recipient-id }
      (merge recipient-data { percentage: new-percentage })
    )
    (ok true)
  )
)

;; Emergency withdrawal (contract owner only)
(define-public (emergency-withdraw (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (ok true)
  )
)

;; Get contract balance
(define-read-only (get-contract-balance)
  (stx-get-balance (as-contract tx-sender))
)