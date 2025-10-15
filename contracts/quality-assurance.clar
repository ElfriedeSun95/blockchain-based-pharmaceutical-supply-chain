;; quality-assurance
;; Coordinates quality control checkpoints and temperature monitoring throughout the supply chain
;; Manages recall procedures, patient safety alerts, and compliance reporting

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_CHECKPOINT_NOT_FOUND (err u201))
(define-constant ERR_INVALID_TEMPERATURE (err u202))
(define-constant ERR_ALREADY_EXISTS (err u203))
(define-constant ERR_RECALL_NOT_FOUND (err u204))
(define-constant ERR_INVALID_SEVERITY (err u205))
(define-constant ERR_ALERT_NOT_FOUND (err u206))

;; Severity levels
(define-constant SEVERITY_LOW u1)
(define-constant SEVERITY_MEDIUM u2)
(define-constant SEVERITY_HIGH u3)
(define-constant SEVERITY_CRITICAL u4)

;; Quality status
(define-constant QUALITY_PASSED u1)
(define-constant QUALITY_FAILED u2)
(define-constant QUALITY_UNDER_REVIEW u3)
(define-constant QUALITY_APPROVED u4)

;; Data structures
(define-map quality-checkpoints
  { checkpoint-id: (string-ascii 64) }
  {
    batch-id: (string-ascii 64),
    checkpoint-type: (string-ascii 100),
    location: (string-ascii 200),
    inspector: principal,
    timestamp: uint,
    temperature-recorded: int,
    humidity-level: uint,
    quality-status: uint,
    notes: (string-ascii 500),
    compliance-score: uint
  }
)

(define-map temperature-logs
  { log-id: uint }
  {
    batch-id: (string-ascii 64),
    location: (string-ascii 200),
    temperature: int,
    humidity: uint,
    timestamp: uint,
    recorder: principal,
    within-range: bool
  }
)

(define-map recall-procedures
  { recall-id: (string-ascii 64) }
  {
    batch-ids: (list 50 (string-ascii 64)),
    reason: (string-ascii 500),
    severity-level: uint,
    initiated-by: principal,
    initiated-at: uint,
    affected-locations: (list 20 (string-ascii 200)),
    status: (string-ascii 50),
    completion-date: (optional uint)
  }
)

(define-map safety-alerts
  { alert-id: (string-ascii 64) }
  {
    alert-type: (string-ascii 100),
    message: (string-ascii 1000),
    severity: uint,
    affected-batches: (list 50 (string-ascii 64)),
    created-by: principal,
    created-at: uint,
    expires-at: uint,
    acknowledged-by: (list 50 principal)
  }
)

(define-map authorized-inspectors
  { inspector: principal }
  {
    role: (string-ascii 50),
    certification-level: uint,
    authorized-by: principal,
    authorization-date: uint,
    active: bool
  }
)

(define-map compliance-reports
  { report-id: (string-ascii 64) }
  {
    reporting-period: (string-ascii 50),
    total-checkpoints: uint,
    passed-checkpoints: uint,
    failed-checkpoints: uint,
    average-compliance-score: uint,
    generated-by: principal,
    generated-at: uint
  }
)

;; Data variables
(define-data-var next-log-id uint u1)
(define-data-var total-checkpoints uint u0)
(define-data-var total-recalls uint u0)
(define-data-var total-alerts uint u0)
(define-data-var contract-paused bool false)

;; Private functions
(define-private (is-authorized-inspector (inspector principal))
  (match (map-get? authorized-inspectors { inspector: inspector })
    auth-info (get active auth-info)
    false
  )
)

(define-private (is-valid-severity (severity uint))
  (and (>= severity SEVERITY_LOW) (<= severity SEVERITY_CRITICAL))
)

(define-private (is-valid-quality-status (status uint))
  (and (>= status QUALITY_PASSED) (<= status QUALITY_APPROVED))
)

(define-private (calculate-compliance-score (temperature int) (expected-min int) (expected-max int) (humidity uint))
  (let (
    (temp-in-range (and (>= temperature expected-min) (<= temperature expected-max)))
    (humidity-acceptable (<= humidity u80))
  )
    (if (and temp-in-range humidity-acceptable)
      u100
      (if (or temp-in-range humidity-acceptable)
        u70
        u30
      )
    )
  )
)

(define-private (is-temperature-critical (temperature int) (min-temp int) (max-temp int))
  (or (< temperature (- min-temp 5)) (> temperature (+ max-temp 5)))
)

;; Public functions
(define-public (create-quality-checkpoint
  (checkpoint-id (string-ascii 64))
  (batch-id (string-ascii 64))
  (checkpoint-type (string-ascii 100))
  (location (string-ascii 200))
  (temperature int)
  (humidity uint)
  (expected-temp-min int)
  (expected-temp-max int)
  (notes (string-ascii 500))
)
  (let (
    (compliance-score (calculate-compliance-score temperature expected-temp-min expected-temp-max humidity))
    (quality-status (if (>= compliance-score u80) QUALITY_PASSED QUALITY_FAILED))
  )
    (asserts! (is-authorized-inspector tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? quality-checkpoints { checkpoint-id: checkpoint-id })) ERR_ALREADY_EXISTS)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set quality-checkpoints
      { checkpoint-id: checkpoint-id }
      {
        batch-id: batch-id,
        checkpoint-type: checkpoint-type,
        location: location,
        inspector: tx-sender,
        timestamp: stacks-block-height,
        temperature-recorded: temperature,
        humidity-level: humidity,
        quality-status: quality-status,
        notes: notes,
        compliance-score: compliance-score
      }
    )
    
    ;; Log temperature data
    (unwrap-panic (log-temperature-reading batch-id location temperature humidity (and (>= temperature expected-temp-min) (<= temperature expected-temp-max))))
    
    ;; Create alert if temperature is critical
    (if (is-temperature-critical temperature expected-temp-min expected-temp-max)
      (begin
        (unwrap-panic (create-safety-alert 
          (unwrap-panic (as-max-len? (concat "TEMP-" checkpoint-id) u64))
          "Critical Temperature Alert"
          "Temperature outside acceptable range detected"
          SEVERITY_HIGH
          (list batch-id)
          (+ stacks-block-height u1440) ;; Alert expires in 24 hours (assuming 1 block per minute)
        ))
        true
      )
      true
    )
    
    (var-set total-checkpoints (+ (var-get total-checkpoints) u1))
    (ok checkpoint-id)
  )
)

(define-public (log-temperature-reading
  (batch-id (string-ascii 64))
  (location (string-ascii 200))
  (temperature int)
  (humidity uint)
  (within-range bool)
)
  (let (
    (log-id (var-get next-log-id))
  )
    (asserts! (or (is-authorized-inspector tx-sender) 
                  (is-eq tx-sender CONTRACT_OWNER)) ERR_UNAUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set temperature-logs
      { log-id: log-id }
      {
        batch-id: batch-id,
        location: location,
        temperature: temperature,
        humidity: humidity,
        timestamp: stacks-block-height,
        recorder: tx-sender,
        within-range: within-range
      }
    )
    
    (var-set next-log-id (+ log-id u1))
    (ok log-id)
  )
)

(define-public (initiate-recall
  (recall-id (string-ascii 64))
  (batch-ids (list 50 (string-ascii 64)))
  (reason (string-ascii 500))
  (severity uint)
  (affected-locations (list 20 (string-ascii 200)))
)
  (begin
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER) 
                  (is-authorized-inspector tx-sender)) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? recall-procedures { recall-id: recall-id })) ERR_ALREADY_EXISTS)
    (asserts! (is-valid-severity severity) ERR_INVALID_SEVERITY)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set recall-procedures
      { recall-id: recall-id }
      {
        batch-ids: batch-ids,
        reason: reason,
        severity-level: severity,
        initiated-by: tx-sender,
        initiated-at: stacks-block-height,
        affected-locations: affected-locations,
        status: "ACTIVE",
        completion-date: none
      }
    )
    
    ;; Create safety alert for recall
    (unwrap-panic (create-safety-alert
      (unwrap-panic (as-max-len? (concat "RECALL-" recall-id) u64))
      "Product Recall Notice"
      reason
      severity
      batch-ids
      (+ stacks-block-height u10080) ;; Alert expires in 7 days
    ))
    
    (var-set total-recalls (+ (var-get total-recalls) u1))
    (ok recall-id)
  )
)

(define-public (create-safety-alert
  (alert-id (string-ascii 64))
  (alert-type (string-ascii 100))
  (message (string-ascii 1000))
  (severity uint)
  (affected-batches (list 50 (string-ascii 64)))
  (expires-at uint)
)
  (begin
    (asserts! (or (is-eq tx-sender CONTRACT_OWNER) 
                  (is-authorized-inspector tx-sender)) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? safety-alerts { alert-id: alert-id })) ERR_ALREADY_EXISTS)
    (asserts! (is-valid-severity severity) ERR_INVALID_SEVERITY)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set safety-alerts
      { alert-id: alert-id }
      {
        alert-type: alert-type,
        message: message,
        severity: severity,
        affected-batches: affected-batches,
        created-by: tx-sender,
        created-at: stacks-block-height,
        expires-at: expires-at,
        acknowledged-by: (list)
      }
    )
    
    (var-set total-alerts (+ (var-get total-alerts) u1))
    (ok alert-id)
  )
)

(define-public (acknowledge-alert (alert-id (string-ascii 64)))
  (let (
    (alert-info (unwrap! (map-get? safety-alerts { alert-id: alert-id }) ERR_ALERT_NOT_FOUND))
    (current-acks (get acknowledged-by alert-info))
  )
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set safety-alerts
      { alert-id: alert-id }
      (merge alert-info {
        acknowledged-by: (unwrap-panic (as-max-len? (append current-acks tx-sender) u50))
      })
    )
    (ok true)
  )
)

(define-public (authorize-inspector (inspector principal) (role (string-ascii 50)) (certification-level uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set authorized-inspectors
      { inspector: inspector }
      {
        role: role,
        certification-level: certification-level,
        authorized-by: tx-sender,
        authorization-date: stacks-block-height,
        active: true
      }
    )
    (ok true)
  )
)

(define-public (revoke-inspector-authorization (inspector principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    (match (map-get? authorized-inspectors { inspector: inspector })
      inspector-info (begin
        (map-set authorized-inspectors
          { inspector: inspector }
          (merge inspector-info { active: false })
        )
        (ok true)
      )
      ERR_UNAUTHORIZED
    )
  )
)

(define-public (complete-recall (recall-id (string-ascii 64)))
  (let (
    (recall-info (unwrap! (map-get? recall-procedures { recall-id: recall-id }) ERR_RECALL_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get initiated-by recall-info)) ERR_UNAUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set recall-procedures
      { recall-id: recall-id }
      (merge recall-info {
        status: "COMPLETED",
        completion-date: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-checkpoint-info (checkpoint-id (string-ascii 64)))
  (map-get? quality-checkpoints { checkpoint-id: checkpoint-id })
)

(define-read-only (get-temperature-log (log-id uint))
  (map-get? temperature-logs { log-id: log-id })
)

(define-read-only (get-recall-info (recall-id (string-ascii 64)))
  (map-get? recall-procedures { recall-id: recall-id })
)

(define-read-only (get-safety-alert (alert-id (string-ascii 64)))
  (map-get? safety-alerts { alert-id: alert-id })
)

(define-read-only (is-inspector-authorized (inspector principal))
  (match (map-get? authorized-inspectors { inspector: inspector })
    inspector-info (get active inspector-info)
    false
  )
)

(define-read-only (get-total-checkpoints)
  (var-get total-checkpoints)
)

(define-read-only (get-total-recalls)
  (var-get total-recalls)
)

(define-read-only (get-total-alerts)
  (var-get total-alerts)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

