;; FishToken Catch Tracker Smart Contract
;; Records and verifies catch reports, tracks compliance, and monitors sustainability metrics
;; Ensures transparent and accountable fishing operations

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u2001))
(define-constant ERR-INVALID-VESSEL (err u2002))
(define-constant ERR-INVALID-CATCH-DATA (err u2003))
(define-constant ERR-QUOTA-EXCEEDED (err u2004))
(define-constant ERR-CATCH-NOT-FOUND (err u2005))
(define-constant ERR-INVALID-LOCATION (err u2006))
(define-constant ERR-DUPLICATE-REPORT (err u2007))
(define-constant ERR-VESSEL-SUSPENDED (err u2008))
(define-constant ERR-INSPECTION-FAILED (err u2009))
(define-constant ERR-INVALID-FISH-TYPE (err u2010))
(define-constant ERR-UPDATE-FAILED (err u2011))

;; Fish type constants (matching quota-registry)
(define-constant FISH-TUNA u1)
(define-constant FISH-SALMON u2)
(define-constant FISH-COD u3)
(define-constant FISH-MACKEREL u4)
(define-constant FISH-SARDINE u5)

;; Catch status constants
(define-constant STATUS-REPORTED u1)
(define-constant STATUS-VERIFIED u2)
(define-constant STATUS-DISPUTED u3)
(define-constant STATUS-REJECTED u4)

;; Inspection result constants
(define-constant INSPECTION-PENDING u1)
(define-constant INSPECTION-PASSED u2)
(define-constant INSPECTION-FAILED u3)
(define-constant INSPECTION-WAIVED u4)

;; data vars
(define-data-var next-catch-id uint u1)
(define-data-var total-catches uint u0)
(define-data-var contract-paused bool false)
(define-data-var min-catch-weight uint u1) ;; Minimum reportable catch in kg
(define-data-var max-location-variance uint u1000) ;; Max GPS variance in meters
(define-data-var inspection-threshold uint u1000) ;; Catches over this weight require inspection

;; data maps
;; Main catch records
(define-map catch-records
  { catch-id: uint }
  {
    vessel-id: uint,
    reporter: principal,
    fish-type: uint,
    weight: uint, ;; in kilograms
    catch-date: uint,
    report-date: uint,
    location-lat: int, ;; GPS coordinates * 1000000 for precision
    location-lon: int,
    fishing-method: (string-ascii 30),
    status: uint,
    verified-by: (optional principal),
    verification-date: (optional uint),
    notes: (string-ascii 200)
  }
)

;; Catch inspection details
(define-map catch-inspections
  { catch-id: uint }
  {
    inspector: principal,
    inspection-date: uint,
    actual-weight: uint,
    weight-variance: uint, ;; Difference between reported and actual
    species-verified: bool,
    quality-grade: uint, ;; 1-5 scale
    inspection-result: uint,
    inspector-notes: (string-ascii 300)
  }
)

;; Vessel catch history aggregation
(define-map vessel-catch-summary
  { vessel-id: uint, fish-type: uint, period: uint }
  {
    total-catches: uint,
    total-weight: uint,
    verified-weight: uint,
    average-quality: uint,
    compliance-violations: uint,
    last-catch-date: uint
  }
)

;; Location-based catch tracking for sustainability monitoring
(define-map location-catch-data
  { region-lat: int, region-lon: int, fish-type: uint, period: uint }
  {
    total-catch-weight: uint,
    number-of-vessels: uint,
    average-fish-size: uint,
    sustainability-index: uint, ;; 0-100 scale
    is-overfished: bool
  }
)

;; Compliance violation tracking
(define-map compliance-violations
  { violation-id: uint }
  {
    vessel-id: uint,
    catch-id: uint,
    violation-type: (string-ascii 50),
    severity: uint, ;; 1-5 scale
    reported-date: uint,
    resolved: bool,
    penalty-amount: uint,
    resolution-notes: (string-ascii 200)
  }
)

;; Daily catch limits per vessel type
(define-map daily-catch-limits
  { vessel-type: (string-ascii 20), fish-type: uint }
  { max-daily-catch: uint }
)

;; Counters
(define-data-var next-violation-id uint u1)

;; public functions

;; Submit a catch report
(define-public (submit-catch-report (vessel-id uint) 
                                   (fish-type uint) 
                                   (weight uint)
                                   (catch-date uint)
                                   (location-lat int)
                                   (location-lon int)
                                   (fishing-method (string-ascii 30))
                                   (notes (string-ascii 200)))
  (let ((catch-id (var-get next-catch-id)))
    (asserts! (not (var-get contract-paused)) ERR-UNAUTHORIZED)
    (asserts! (is-valid-fish-type fish-type) ERR-INVALID-FISH-TYPE)
    (asserts! (>= weight (var-get min-catch-weight)) ERR-INVALID-CATCH-DATA)
    (asserts! (<= catch-date stacks-block-height) ERR-INVALID-CATCH-DATA)
    (asserts! (is-valid-location location-lat location-lon) ERR-INVALID-LOCATION)
    
    ;; Verify vessel authorization (simplified - would check vessel registry)
    (asserts! (> vessel-id u0) ERR-INVALID-VESSEL)
    
    ;; Record the catch
    (map-set catch-records
      { catch-id: catch-id }
      {
        vessel-id: vessel-id,
        reporter: tx-sender,
        fish-type: fish-type,
        weight: weight,
        catch-date: catch-date,
        report-date: stacks-block-height,
        location-lat: location-lat,
        location-lon: location-lon,
        fishing-method: fishing-method,
        status: STATUS-REPORTED,
        verified-by: none,
        verification-date: none,
        notes: notes
      }
    )
    
    ;; Update aggregated data 
    (unwrap-panic (update-vessel-catch-summary vessel-id fish-type weight stacks-block-height))
    (unwrap-panic (update-location-catch-data location-lat location-lon fish-type weight))
    
    ;; Check if inspection is required
    (if (>= weight (var-get inspection-threshold))
      (unwrap-panic (schedule-inspection catch-id))
      true
    )
    
    ;; Update counters
    (var-set next-catch-id (+ catch-id u1))
    (var-set total-catches (+ (var-get total-catches) u1))
    
    (ok catch-id)
  )
)

;; Verify a catch report (inspector only)
(define-public (verify-catch-report (catch-id uint) 
                                   (verified-weight uint)
                                   (species-verified bool)
                                   (quality-grade uint)
                                   (inspector-notes (string-ascii 300)))
  (let ((catch-info (unwrap! (map-get? catch-records { catch-id: catch-id }) ERR-CATCH-NOT-FOUND))
        (weight-variance (if (>= verified-weight (get weight catch-info))
                           (- verified-weight (get weight catch-info))
                           (- (get weight catch-info) verified-weight))))
    ;; Only authorized inspectors can verify (simplified check)
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (>= quality-grade u1) ERR-INVALID-CATCH-DATA)
    (asserts! (<= quality-grade u5) ERR-INVALID-CATCH-DATA)
    
    ;; Update catch record with verification
    (map-set catch-records
      { catch-id: catch-id }
      (merge catch-info {
        status: STATUS-VERIFIED,
        verified-by: (some tx-sender),
        verification-date: (some stacks-block-height)
      })
    )
    
    ;; Record inspection details
    (map-set catch-inspections
      { catch-id: catch-id }
      {
        inspector: tx-sender,
        inspection-date: stacks-block-height,
        actual-weight: verified-weight,
        weight-variance: weight-variance,
        species-verified: species-verified,
        quality-grade: quality-grade,
        inspection-result: (if (and species-verified (<= weight-variance u50)) 
                             INSPECTION-PASSED 
                             INSPECTION-FAILED),
        inspector-notes: inspector-notes
      }
    )
    
    ;; Check for compliance violations
    (if (or (not species-verified) (> weight-variance u100))
      (unwrap-panic (create-compliance-violation (get vessel-id catch-info) 
                                               catch-id 
                                               "Weight/Species Discrepancy" 
                                               u3))
      u0
    )
    
    (ok true)
  )
)

;; Report a compliance violation
(define-public (report-violation (vessel-id uint) 
                                (catch-id uint) 
                                (violation-type (string-ascii 50)) 
                                (severity uint)
                                (penalty-amount uint)
                                (notes (string-ascii 200)))
  (let ((violation-id (var-get next-violation-id)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (>= severity u1) ERR-INVALID-CATCH-DATA)
    (asserts! (<= severity u5) ERR-INVALID-CATCH-DATA)
    
    (map-set compliance-violations
      { violation-id: violation-id }
      {
        vessel-id: vessel-id,
        catch-id: catch-id,
        violation-type: violation-type,
        severity: severity,
        reported-date: stacks-block-height,
        resolved: false,
        penalty-amount: penalty-amount,
        resolution-notes: notes
      }
    )
    
    (var-set next-violation-id (+ violation-id u1))
    (ok violation-id)
  )
)

;; Update daily catch limits (admin only)
(define-public (set-daily-catch-limit (vessel-type (string-ascii 20)) 
                                     (fish-type uint) 
                                     (max-daily-catch uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-valid-fish-type fish-type) ERR-INVALID-FISH-TYPE)
    (asserts! (> max-daily-catch u0) ERR-INVALID-CATCH-DATA)
    
    (map-set daily-catch-limits
      { vessel-type: vessel-type, fish-type: fish-type }
      { max-daily-catch: max-daily-catch }
    )
    (ok true)
  )
)

;; read only functions

;; Get catch record details
(define-read-only (get-catch-record (catch-id uint))
  (map-get? catch-records { catch-id: catch-id })
)

;; Get inspection details
(define-read-only (get-inspection-details (catch-id uint))
  (map-get? catch-inspections { catch-id: catch-id })
)

;; Get vessel catch summary
(define-read-only (get-vessel-catch-summary (vessel-id uint) (fish-type uint) (period uint))
  (map-get? vessel-catch-summary { vessel-id: vessel-id, fish-type: fish-type, period: period })
)

;; Get location catch data for sustainability monitoring
(define-read-only (get-location-catch-data (region-lat int) (region-lon int) (fish-type uint) (period uint))
  (map-get? location-catch-data { region-lat: region-lat, region-lon: region-lon, fish-type: fish-type, period: period })
)

;; Get compliance violation details
(define-read-only (get-violation-details (violation-id uint))
  (map-get? compliance-violations { violation-id: violation-id })
)

;; Get daily catch limit
(define-read-only (get-daily-catch-limit (vessel-type (string-ascii 20)) (fish-type uint))
  (map-get? daily-catch-limits { vessel-type: vessel-type, fish-type: fish-type })
)

;; Check if fish type is valid
(define-read-only (is-valid-fish-type (fish-type uint))
  (or (is-eq fish-type FISH-TUNA)
      (is-eq fish-type FISH-SALMON)
      (is-eq fish-type FISH-COD)
      (is-eq fish-type FISH-MACKEREL)
      (is-eq fish-type FISH-SARDINE))
)

;; Get total catches count
(define-read-only (get-total-catches)
  (var-get total-catches)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-catches: (var-get total-catches),
    paused: (var-get contract-paused),
    min-catch-weight: (var-get min-catch-weight),
    inspection-threshold: (var-get inspection-threshold)
  }
)

;; private functions

;; Validate GPS coordinates (simplified)
(define-private (is-valid-location (lat int) (lon int))
  (and (>= lat -90000000) (<= lat 90000000)    ;; Latitude range
       (>= lon -180000000) (<= lon 180000000)) ;; Longitude range
)

;; Schedule inspection for large catches
(define-private (schedule-inspection (catch-id uint))
  (begin
    ;; In a real implementation, this would notify inspectors
    ;; For now, we'll just mark it as requiring inspection
    (ok true)
  )
)

;; Update vessel catch summary
(define-private (update-vessel-catch-summary (vessel-id uint) (fish-type uint) (weight uint) (catch-date uint))
  (let ((period (get-current-period catch-date))
        (existing (map-get? vessel-catch-summary { vessel-id: vessel-id, fish-type: fish-type, period: period })))
    (begin
      (match existing
        summary (map-set vessel-catch-summary
                        { vessel-id: vessel-id, fish-type: fish-type, period: period }
                        {
                          total-catches: (+ (get total-catches summary) u1),
                          total-weight: (+ (get total-weight summary) weight),
                          verified-weight: (get verified-weight summary),
                          average-quality: (get average-quality summary),
                          compliance-violations: (get compliance-violations summary),
                          last-catch-date: catch-date
                        })
        (map-set vessel-catch-summary
                { vessel-id: vessel-id, fish-type: fish-type, period: period }
                {
                  total-catches: u1,
                  total-weight: weight,
                  verified-weight: u0,
                  average-quality: u0,
                  compliance-violations: u0,
                  last-catch-date: catch-date
                })
      )
      (ok true)
    )
  )
)

;; Update location-based catch data
(define-private (update-location-catch-data (lat int) (lon int) (fish-type uint) (weight uint))
  (let ((region-lat (/ lat 10000)) ;; Group into regions
        (region-lon (/ lon 10000))
        (period (get-current-period stacks-block-height))
        (existing (map-get? location-catch-data { region-lat: region-lat, region-lon: region-lon, fish-type: fish-type, period: period })))
    (begin
      (match existing
        data (map-set location-catch-data
                     { region-lat: region-lat, region-lon: region-lon, fish-type: fish-type, period: period }
                     (merge data {
                       total-catch-weight: (+ (get total-catch-weight data) weight)
                     }))
        (map-set location-catch-data
                { region-lat: region-lat, region-lon: region-lon, fish-type: fish-type, period: period }
                {
                  total-catch-weight: weight,
                  number-of-vessels: u1,
                  average-fish-size: weight,
                  sustainability-index: u100,
                  is-overfished: false
                })
      )
      (ok true)
    )
  )
)

;; Create compliance violation
(define-private (create-compliance-violation (vessel-id uint) (catch-id uint) (violation-type (string-ascii 50)) (severity uint))
  (let ((violation-id (var-get next-violation-id)))
    (map-set compliance-violations
      { violation-id: violation-id }
      {
        vessel-id: vessel-id,
        catch-id: catch-id,
        violation-type: violation-type,
        severity: severity,
        reported-date: stacks-block-height,
        resolved: false,
        penalty-amount: (* severity u100), ;; Base penalty calculation
        resolution-notes: ""
      }
    )
    (var-set next-violation-id (+ violation-id u1))
    (ok violation-id)
  )
)

;; Get current period (monthly periods)
(define-private (get-current-period (timestamp uint))
  (/ timestamp u4380) ;; Approximately 1 month in blocks
)

