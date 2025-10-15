;; drug-traceability
;; Manages pharmaceutical product tracking from manufacturing through distribution to pharmacy delivery
;; Handles batch tracking, expiration date monitoring, authenticity verification, and audit trails

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_BATCH_NOT_FOUND (err u101))
(define-constant ERR_INVALID_BATCH (err u102))
(define-constant ERR_EXPIRED_BATCH (err u103))
(define-constant ERR_ALREADY_EXISTS (err u104))
(define-constant ERR_INVALID_STATUS (err u105))
(define-constant ERR_INVALID_EXPIRY (err u106))

;; Status constants
(define-constant STATUS_MANUFACTURED u1)
(define-constant STATUS_IN_TRANSIT u2)
(define-constant STATUS_AT_DISTRIBUTOR u3)
(define-constant STATUS_AT_PHARMACY u4)
(define-constant STATUS_DISPENSED u5)
(define-constant STATUS_EXPIRED u6)
(define-constant STATUS_RECALLED u7)

;; Data structures
(define-map drug-batches
  { batch-id: (string-ascii 64) }
  {
    manufacturer: principal,
    drug-name: (string-ascii 100),
    batch-number: (string-ascii 50),
    manufacture-date: uint,
    expiry-date: uint,
    quantity: uint,
    current-status: uint,
    current-location: (string-ascii 200),
    temperature-range: { min: int, max: int },
    authenticity-hash: (buff 32),
    created-at: uint,
    last-updated: uint
  }
)

(define-map batch-events
  { batch-id: (string-ascii 64), event-id: uint }
  {
    event-type: (string-ascii 50),
    timestamp: uint,
    location: (string-ascii 200),
    handler: principal,
    status-change: uint,
    temperature: (optional int),
    notes: (string-ascii 500)
  }
)

(define-map authorized-handlers
  { handler: principal }
  {
    role: (string-ascii 50),
    authorized-by: principal,
    authorization-date: uint,
    active: bool
  }
)

(define-map batch-authenticity
  { batch-id: (string-ascii 64) }
  {
    verification-count: uint,
    last-verification: uint,
    verified-by: principal,
    authenticity-score: uint
  }
)

;; Data variables
(define-data-var next-event-id uint u1)
(define-data-var total-batches uint u0)
(define-data-var contract-paused bool false)

;; Private functions
(define-private (is-authorized (handler principal) (required-role (string-ascii 50)))
  (match (map-get? authorized-handlers { handler: handler })
    auth-info (and (get active auth-info) (is-eq (get role auth-info) required-role))
    false
  )
)

(define-private (is-valid-status (status uint))
  (and (>= status STATUS_MANUFACTURED) (<= status STATUS_RECALLED))
)

(define-private (is-batch-expired (batch-id (string-ascii 64)))
  (match (map-get? drug-batches { batch-id: batch-id })
    batch-info (> stacks-block-height (get expiry-date batch-info))
    true
  )
)

(define-private (generate-authenticity-hash (batch-id (string-ascii 64)) (manufacturer principal) (batch-number (string-ascii 50)))
  (keccak256 (concat (concat (unwrap-panic (to-consensus-buff? batch-id)) 
                             (unwrap-panic (to-consensus-buff? manufacturer)))
                     (unwrap-panic (to-consensus-buff? batch-number))))
)

(define-private (update-batch-status (batch-id (string-ascii 64)) (new-status uint) (location (string-ascii 200)) (notes (string-ascii 500)))
  (let (
    (current-batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    (event-id (var-get next-event-id))
  )
    (asserts! (is-valid-status new-status) ERR_INVALID_STATUS)
    (map-set drug-batches 
      { batch-id: batch-id }
      (merge current-batch {
        current-status: new-status,
        current-location: location,
        last-updated: stacks-block-height
      })
    )
    (map-set batch-events
      { batch-id: batch-id, event-id: event-id }
      {
        event-type: "status-update",
        timestamp: stacks-block-height,
        location: location,
        handler: tx-sender,
        status-change: new-status,
        temperature: none,
        notes: notes
      }
    )
    (var-set next-event-id (+ event-id u1))
    (ok new-status)
  )
)

;; Public functions
(define-public (register-drug-batch 
  (batch-id (string-ascii 64))
  (drug-name (string-ascii 100))
  (batch-number (string-ascii 50))
  (manufacture-date uint)
  (expiry-date uint)
  (quantity uint)
  (temperature-min int)
  (temperature-max int)
)
  (let (
    (authenticity-hash (generate-authenticity-hash batch-id tx-sender batch-number))
  )
    (asserts! (is-authorized tx-sender "manufacturer") ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? drug-batches { batch-id: batch-id })) ERR_ALREADY_EXISTS)
    (asserts! (> expiry-date manufacture-date) ERR_INVALID_EXPIRY)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set drug-batches
      { batch-id: batch-id }
      {
        manufacturer: tx-sender,
        drug-name: drug-name,
        batch-number: batch-number,
        manufacture-date: manufacture-date,
        expiry-date: expiry-date,
        quantity: quantity,
        current-status: STATUS_MANUFACTURED,
        current-location: "Manufacturing Facility",
        temperature-range: { min: temperature-min, max: temperature-max },
        authenticity-hash: authenticity-hash,
        created-at: stacks-block-height,
        last-updated: stacks-block-height
      }
    )
    
    (map-set batch-authenticity
      { batch-id: batch-id }
      {
        verification-count: u1,
        last-verification: stacks-block-height,
        verified-by: tx-sender,
        authenticity-score: u100
      }
    )
    
    (var-set total-batches (+ (var-get total-batches) u1))
    (ok batch-id)
  )
)

(define-public (update-batch-location 
  (batch-id (string-ascii 64))
  (new-status uint)
  (location (string-ascii 200))
  (temperature (optional int))
  (notes (string-ascii 500))
)
  (let (
    (current-batch (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    (event-id (var-get next-event-id))
  )
    (asserts! (or (is-authorized tx-sender "distributor") 
                  (is-authorized tx-sender "pharmacy")
                  (is-authorized tx-sender "manufacturer")) ERR_UNAUTHORIZED)
    (asserts! (not (is-batch-expired batch-id)) ERR_EXPIRED_BATCH)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    ;; Log the location update event
    (map-set batch-events
      { batch-id: batch-id, event-id: event-id }
      {
        event-type: "location-update",
        timestamp: stacks-block-height,
        location: location,
        handler: tx-sender,
        status-change: new-status,
        temperature: temperature,
        notes: notes
      }
    )
    
    (var-set next-event-id (+ event-id u1))
    (update-batch-status batch-id new-status location notes)
  )
)

(define-public (verify-authenticity (batch-id (string-ascii 64)) (provided-hash (buff 32)))
  (let (
    (batch-info (unwrap! (map-get? drug-batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    (auth-info (unwrap! (map-get? batch-authenticity { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
  )
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (if (is-eq (get authenticity-hash batch-info) provided-hash)
      (begin
        (map-set batch-authenticity
          { batch-id: batch-id }
          (merge auth-info {
            verification-count: (+ (get verification-count auth-info) u1),
            last-verification: stacks-block-height,
            verified-by: tx-sender,
            authenticity-score: u100
          })
        )
        (ok true)
      )
      (begin
        (map-set batch-authenticity
          { batch-id: batch-id }
          (merge auth-info {
            verification-count: (+ (get verification-count auth-info) u1),
            last-verification: stacks-block-height,
            verified-by: tx-sender,
            authenticity-score: u0
          })
        )
        (ok false)
      )
    )
  )
)

(define-public (authorize-handler (handler principal) (role (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    
    (map-set authorized-handlers
      { handler: handler }
      {
        role: role,
        authorized-by: tx-sender,
        authorization-date: stacks-block-height,
        active: true
      }
    )
    (ok true)
  )
)

(define-public (revoke-handler-authorization (handler principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    (match (map-get? authorized-handlers { handler: handler })
      auth-info (begin
        (map-set authorized-handlers
          { handler: handler }
          (merge auth-info { active: false })
        )
        (ok true)
      )
      ERR_UNAUTHORIZED
    )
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
(define-read-only (get-batch-info (batch-id (string-ascii 64)))
  (map-get? drug-batches { batch-id: batch-id })
)

(define-read-only (get-batch-events (batch-id (string-ascii 64)) (event-id uint))
  (map-get? batch-events { batch-id: batch-id, event-id: event-id })
)

(define-read-only (get-authenticity-info (batch-id (string-ascii 64)))
  (map-get? batch-authenticity { batch-id: batch-id })
)

(define-read-only (is-handler-authorized (handler principal))
  (match (map-get? authorized-handlers { handler: handler })
    auth-info (get active auth-info)
    false
  )
)

(define-read-only (get-total-batches)
  (var-get total-batches)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

