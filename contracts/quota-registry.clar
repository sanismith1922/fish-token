;; FishToken Quota Registry Smart Contract
;; Manages fishing vessel registration, quota issuance, transfers, and compliance tracking
;; Implements a comprehensive system for sustainable fishing quota management

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u1001))
(define-constant ERR-VESSEL-NOT-FOUND (err u1002))
(define-constant ERR-VESSEL-ALREADY-EXISTS (err u1003))
(define-constant ERR-INSUFFICIENT-QUOTA (err u1004))
(define-constant ERR-INVALID-AMOUNT (err u1005))
(define-constant ERR-QUOTA-EXPIRED (err u1006))
(define-constant ERR-VESSEL-SUSPENDED (err u1007))
(define-constant ERR-INVALID-FISH-TYPE (err u1008))
(define-constant ERR-TRANSFER-FAILED (err u1009))
(define-constant ERR-QUOTA-LOCKED (err u1010))

;; Fish type constants
(define-constant FISH-TUNA u1)
(define-constant FISH-SALMON u2)
(define-constant FISH-COD u3)
(define-constant FISH-MACKEREL u4)
(define-constant FISH-SARDINE u5)

;; Vessel status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-SUSPENDED u2)
(define-constant STATUS-REVOKED u3)

;; data vars
(define-data-var next-vessel-id uint u1)
(define-data-var total-vessels uint u0)
(define-data-var contract-paused bool false)
(define-data-var quota-season-start uint u0)
(define-data-var quota-season-end uint u52560) ;; ~1 year in blocks

;; data maps
;; Vessel registry with comprehensive vessel information
(define-map vessels 
  { vessel-id: uint }
  {
    owner: principal,
    vessel-name: (string-ascii 50),
    vessel-type: (string-ascii 20),
    length: uint, ;; in meters
    registration-date: uint,
    status: uint,
    license-expiry: uint,
    home-port: (string-ascii 30),
    captain: (string-ascii 40)
  }
)

;; Quota allocations per vessel and fish type
(define-map quota-allocations
  { vessel-id: uint, fish-type: uint, season: uint }
  {
    total-allocated: uint, ;; in kilograms
    used-quota: uint,
    remaining-quota: uint,
    allocation-date: uint,
    is-transferable: bool,
    is-locked: bool
  }
)

;; Quota transfer history
(define-map quota-transfers
  { transfer-id: uint }
  {
    from-vessel: uint,
    to-vessel: uint,
    fish-type: uint,
    amount: uint,
    transfer-date: uint,
    transfer-fee: uint,
    season: uint
  }
)

;; Vessel performance tracking
(define-map vessel-performance
  { vessel-id: uint, season: uint }
  {
    total-catch: uint,
    compliance-score: uint, ;; 0-100
    violations: uint,
    sustainability-rating: uint, ;; 1-5 stars
    efficiency-rating: uint ;; quota used vs allocated ratio
  }
)

;; Principal to vessel mapping for easy lookup
(define-map principal-to-vessel
  { owner: principal }
  { vessel-id: uint }
)

;; Transfer counter
(define-data-var next-transfer-id uint u1)

;; public functions

;; Register a new fishing vessel
(define-public (register-vessel (vessel-name (string-ascii 50)) 
                               (vessel-type (string-ascii 20))
                               (length uint)
                               (home-port (string-ascii 30))
                               (captain (string-ascii 40))
                               (license-duration uint))
  (let ((vessel-id (var-get next-vessel-id)))
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (> length u0) ERR-INVALID-AMOUNT)
    (asserts! (> license-duration u0) ERR-INVALID-AMOUNT)
    
    ;; Check if principal already has a vessel registered
    (asserts! (is-none (map-get? principal-to-vessel { owner: tx-sender })) ERR-VESSEL-ALREADY-EXISTS)
    
    ;; Register the vessel
    (map-set vessels
      { vessel-id: vessel-id }
      {
        owner: tx-sender,
        vessel-name: vessel-name,
        vessel-type: vessel-type,
        length: length,
        registration-date: stacks-block-height,
        status: STATUS-ACTIVE,
        license-expiry: (+ stacks-block-height license-duration),
        home-port: home-port,
        captain: captain
      }
    )
    
    ;; Map principal to vessel
    (map-set principal-to-vessel { owner: tx-sender } { vessel-id: vessel-id })
    
    ;; Update counters
    (var-set next-vessel-id (+ vessel-id u1))
    (var-set total-vessels (+ (var-get total-vessels) u1))
    
    (ok vessel-id)
  )
)

;; Allocate quota to a vessel for specific fish type
(define-public (allocate-quota (vessel-id uint) (fish-type uint) (amount uint))
  (let ((current-season (get-current-season))
        (vessel-info (unwrap! (map-get? vessels { vessel-id: vessel-id }) ERR-VESSEL-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-valid-fish-type fish-type) ERR-INVALID-FISH-TYPE)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (is-eq (get status vessel-info) STATUS-ACTIVE) ERR-VESSEL-SUSPENDED)
    (asserts! (> (get license-expiry vessel-info) stacks-block-height) ERR-QUOTA-EXPIRED)
    
    (map-set quota-allocations
      { vessel-id: vessel-id, fish-type: fish-type, season: current-season }
      {
        total-allocated: amount,
        used-quota: u0,
        remaining-quota: amount,
        allocation-date: stacks-block-height,
        is-transferable: true,
        is-locked: false
      }
    )
    
    (ok true)
  )
)

;; Transfer quota between vessels
(define-public (transfer-quota (from-vessel-id uint) 
                              (to-vessel-id uint) 
                              (fish-type uint) 
                              (amount uint))
  (let ((current-season (get-current-season))
        (transfer-id (var-get next-transfer-id))
        (from-quota (unwrap! (map-get? quota-allocations 
                                     { vessel-id: from-vessel-id, fish-type: fish-type, season: current-season })
                            ERR-VESSEL-NOT-FOUND))
        (to-quota-opt (map-get? quota-allocations 
                              { vessel-id: to-vessel-id, fish-type: fish-type, season: current-season }))
        (from-vessel (unwrap! (map-get? vessels { vessel-id: from-vessel-id }) ERR-VESSEL-NOT-FOUND))
        (to-vessel (unwrap! (map-get? vessels { vessel-id: to-vessel-id }) ERR-VESSEL-NOT-FOUND))
        (transfer-fee (/ amount u100))) ;; 1% transfer fee
        
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-eq tx-sender (get owner from-vessel)) ERR-UNAUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (get is-transferable from-quota) ERR-QUOTA-LOCKED)
    (asserts! (not (get is-locked from-quota)) ERR-QUOTA-LOCKED)
    (asserts! (>= (get remaining-quota from-quota) amount) ERR-INSUFFICIENT-QUOTA)
    (asserts! (is-eq (get status from-vessel) STATUS-ACTIVE) ERR-VESSEL-SUSPENDED)
    (asserts! (is-eq (get status to-vessel) STATUS-ACTIVE) ERR-VESSEL-SUSPENDED)
    
    ;; Update from-vessel quota
    (map-set quota-allocations
      { vessel-id: from-vessel-id, fish-type: fish-type, season: current-season }
      (merge from-quota { remaining-quota: (- (get remaining-quota from-quota) amount) })
    )
    
    ;; Update or create to-vessel quota
    (match to-quota-opt
      to-quota (map-set quota-allocations
                      { vessel-id: to-vessel-id, fish-type: fish-type, season: current-season }
                      (merge to-quota { 
                        total-allocated: (+ (get total-allocated to-quota) amount),
                        remaining-quota: (+ (get remaining-quota to-quota) amount)
                      }))
      ;; Create new allocation if none exists
      (map-set quota-allocations
             { vessel-id: to-vessel-id, fish-type: fish-type, season: current-season }
             {
               total-allocated: amount,
               used-quota: u0,
               remaining-quota: amount,
               allocation-date: stacks-block-height,
               is-transferable: true,
               is-locked: false
             })
    )
    
    ;; Record transfer
    (map-set quota-transfers
      { transfer-id: transfer-id }
      {
        from-vessel: from-vessel-id,
        to-vessel: to-vessel-id,
        fish-type: fish-type,
        amount: amount,
        transfer-date: stacks-block-height,
        transfer-fee: transfer-fee,
        season: current-season
      }
    )
    
    (var-set next-transfer-id (+ transfer-id u1))
    (ok transfer-id)
  )
)

;; Update vessel status (admin only)
(define-public (update-vessel-status (vessel-id uint) (new-status uint))
  (let ((vessel-info (unwrap! (map-get? vessels { vessel-id: vessel-id }) ERR-VESSEL-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (or (is-eq new-status STATUS-ACTIVE) 
                  (is-eq new-status STATUS-SUSPENDED) 
                  (is-eq new-status STATUS-REVOKED)) ERR-INVALID-AMOUNT)
    
    (map-set vessels
      { vessel-id: vessel-id }
      (merge vessel-info { status: new-status })
    )
    
    (ok true)
  )
)

;; read only functions

;; Get vessel information
(define-read-only (get-vessel-info (vessel-id uint))
  (map-get? vessels { vessel-id: vessel-id })
)

;; Get quota allocation for vessel and fish type
(define-read-only (get-quota-allocation (vessel-id uint) (fish-type uint) (season uint))
  (map-get? quota-allocations { vessel-id: vessel-id, fish-type: fish-type, season: season })
)

;; Get current season
(define-read-only (get-current-season)
  (/ (- stacks-block-height (var-get quota-season-start)) u52560) ;; Approximately 1 year per season
)

;; Get vessel by owner
(define-read-only (get-vessel-by-owner (owner principal))
  (map-get? principal-to-vessel { owner: owner })
)

;; Get transfer details
(define-read-only (get-transfer-details (transfer-id uint))
  (map-get? quota-transfers { transfer-id: transfer-id })
)

;; Get vessel performance
(define-read-only (get-vessel-performance (vessel-id uint) (season uint))
  (map-get? vessel-performance { vessel-id: vessel-id, season: season })
)

;; Get total vessels count
(define-read-only (get-total-vessels)
  (var-get total-vessels)
)

;; Check if fish type is valid
(define-read-only (is-valid-fish-type (fish-type uint))
  (or (is-eq fish-type FISH-TUNA)
      (is-eq fish-type FISH-SALMON)
      (is-eq fish-type FISH-COD)
      (is-eq fish-type FISH-MACKEREL)
      (is-eq fish-type FISH-SARDINE))
)

;; Get contract status
(define-read-only (get-contract-status)
  {
    paused: (var-get contract-paused),
    total-vessels: (var-get total-vessels),
    current-season: (get-current-season),
    season-start: (var-get quota-season-start),
    season-end: (var-get quota-season-end)
  }
)

;; private functions

;; Initialize vessel performance tracking
(define-private (init-vessel-performance (vessel-id uint) (season uint))
  (map-set vessel-performance
    { vessel-id: vessel-id, season: season }
    {
      total-catch: u0,
      compliance-score: u100,
      violations: u0,
      sustainability-rating: u5,
      efficiency-rating: u0
    }
  )
)

