;; Medicine Batch Tracer Smart Contract
;; Records manufacturing batches, tracks distribution, pharmacy dispensing,
;; patient receipt verification, and enables anti-counterfeiting checks

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_BATCH_NOT_FOUND (err u101))
(define-constant ERR_BATCH_EXISTS (err u102))
(define-constant ERR_INVALID_STATUS (err u103))
(define-constant ERR_ALREADY_DISPENSED (err u104))
(define-constant ERR_RECALLED (err u105))
(define-constant ERR_INVALID_QUANTITY (err u106))
(define-constant ERR_EXPIRED (err u107))
(define-constant ERR_ALREADY_VERIFIED (err u108))

;; Batch Status
(define-constant STATUS_MANUFACTURED u0)
(define-constant STATUS_IN_TRANSIT u1)
(define-constant STATUS_AT_DISTRIBUTOR u2)
(define-constant STATUS_AT_PHARMACY u3)
(define-constant STATUS_DISPENSED u4)
(define-constant STATUS_RECALLED u5)

;; Data Variables
(define-data-var batch-nonce uint u0)
(define-data-var transaction-nonce uint u0)

;; Data Maps
(define-map batches
  { batch-id: uint }
  {
    batch-number: (string-ascii 50),
    drug-name: (string-ascii 100),
    manufacturer: principal,
    manufacture-date: uint,
    expiry-date: uint,
    quantity: uint,
    remaining-quantity: uint,
    status: uint,
    is-recalled: bool,
    recall-reason: (optional (string-ascii 200))
  }
)

(define-map batch-serials
  { batch-id: uint, serial-number: (string-ascii 50) }
  {
    is-valid: bool,
    is-dispensed: bool,
    dispensed-to: (optional principal),
    dispensed-at: (optional uint)
  }
)

(define-map distribution-chain
  { batch-id: uint, sequence: uint }
  {
    from-party: principal,
    to-party: principal,
    transfer-date: uint,
    location: (string-ascii 100),
    verified: bool,
    verification-hash: (buff 32)
  }
)

(define-map pharmacy-inventory
  { pharmacy: principal, batch-id: uint }
  {
    quantity-received: uint,
    quantity-dispensed: uint,
    received-at: uint,
    verified: bool
  }
)

(define-map dispensing-records
  { transaction-id: uint }
  {
    batch-id: uint,
    serial-number: (string-ascii 50),
    pharmacy: principal,
    patient: principal,
    dispensed-at: uint,
    prescription-hash: (buff 32)
  }
)

(define-map manufacturer-registry
  { manufacturer: principal }
  {
    name: (string-ascii 100),
    license-number: (string-ascii 50),
    total-batches: uint,
    is-authorized: bool
  }
)

(define-map verification-log
  { batch-id: uint, verifier: principal }
  {
    verification-date: uint,
    verification-type: (string-ascii 50),
    passed: bool,
    notes: (optional (string-ascii 200))
  }
)

;; Private Functions

(define-private (calculate-verification-hash (batch-id uint) (serial (string-ascii 50)))
  (sha256 (concat
    (concat
      (unwrap-panic (to-consensus-buff? batch-id))
      (unwrap-panic (to-consensus-buff? serial))
    )
    (unwrap-panic (to-consensus-buff? stacks-block-height))
  ))
)

(define-private (is-authorized-manufacturer (manufacturer principal))
  (match (map-get? manufacturer-registry { manufacturer: manufacturer })
    registry (get is-authorized registry)
    false
  )
)

;; Public Functions

;; Register manufacturer
(define-public (register-manufacturer (name (string-ascii 100)) (license-number (string-ascii 50)))
  (begin
    (map-set manufacturer-registry
      { manufacturer: tx-sender }
      {
        name: name,
        license-number: license-number,
        total-batches: u0,
        is-authorized: true
      }
    )
    (ok true)
  )
)

;; Create a new pharmaceutical batch
(define-public (create-batch
  (batch-number (string-ascii 50))
  (drug-name (string-ascii 100))
  (manufacture-date uint)
  (expiry-date uint)
  (quantity uint)
)
  (let
    (
      (batch-id (+ (var-get batch-nonce) u1))
      (manufacturer-data (unwrap! (map-get? manufacturer-registry { manufacturer: tx-sender }) ERR_UNAUTHORIZED))
    )
    (asserts! (get is-authorized manufacturer-data) ERR_UNAUTHORIZED)
    (asserts! (> quantity u0) ERR_INVALID_QUANTITY)
    (asserts! (> expiry-date manufacture-date) ERR_INVALID_STATUS)
    (asserts! (> expiry-date stacks-block-height) ERR_EXPIRED)
    
    (map-set batches
      { batch-id: batch-id }
      {
        batch-number: batch-number,
        drug-name: drug-name,
        manufacturer: tx-sender,
        manufacture-date: manufacture-date,
        expiry-date: expiry-date,
        quantity: quantity,
        remaining-quantity: quantity,
        status: STATUS_MANUFACTURED,
        is-recalled: false,
        recall-reason: none
      }
    )
    
    ;; Update manufacturer stats
    (map-set manufacturer-registry
      { manufacturer: tx-sender }
      (merge manufacturer-data { total-batches: (+ (get total-batches manufacturer-data) u1) })
    )
    
    (var-set batch-nonce batch-id)
    (ok batch-id)
  )
)

;; Register serial numbers for batch
(define-public (register-serial (batch-id uint) (serial-number (string-ascii 50)))
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get manufacturer batch)) ERR_UNAUTHORIZED)
    
    (map-set batch-serials
      { batch-id: batch-id, serial-number: serial-number }
      {
        is-valid: true,
        is-dispensed: false,
        dispensed-to: none,
        dispensed-at: none
      }
    )
    
    (ok true)
  )
)

;; Record distribution transfer
(define-public (record-distribution
  (batch-id uint)
  (to-party principal)
  (location (string-ascii 100))
)
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
      (sequence u1)
      (verification-hash (calculate-verification-hash batch-id ""))
    )
    (asserts! (not (get is-recalled batch)) ERR_RECALLED)
    (asserts! (<= stacks-block-height (get expiry-date batch)) ERR_EXPIRED)
    
    (map-set distribution-chain
      { batch-id: batch-id, sequence: sequence }
      {
        from-party: tx-sender,
        to-party: to-party,
        transfer-date: stacks-block-height,
        location: location,
        verified: false,
        verification-hash: verification-hash
      }
    )
    
    (map-set batches
      { batch-id: batch-id }
      (merge batch { status: STATUS_IN_TRANSIT })
    )
    
    (ok sequence)
  )
)

;; Verify batch receipt
(define-public (verify-receipt (batch-id uint) (sequence uint))
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
      (distribution (unwrap! (map-get? distribution-chain { batch-id: batch-id, sequence: sequence }) ERR_BATCH_NOT_FOUND))
    )
    (asserts! (is-eq tx-sender (get to-party distribution)) ERR_UNAUTHORIZED)
    (asserts! (not (get verified distribution)) ERR_ALREADY_VERIFIED)
    
    (map-set distribution-chain
      { batch-id: batch-id, sequence: sequence }
      (merge distribution { verified: true })
    )
    
    (map-set verification-log
      { batch-id: batch-id, verifier: tx-sender }
      {
        verification-date: stacks-block-height,
        verification-type: "receipt-verification",
        passed: true,
        notes: none
      }
    )
    
    (ok true)
  )
)

;; Pharmacy receives batch
(define-public (pharmacy-receive (batch-id uint) (quantity-received uint))
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    )
    (asserts! (not (get is-recalled batch)) ERR_RECALLED)
    (asserts! (<= stacks-block-height (get expiry-date batch)) ERR_EXPIRED)
    (asserts! (<= quantity-received (get remaining-quantity batch)) ERR_INVALID_QUANTITY)
    
    (map-set pharmacy-inventory
      { pharmacy: tx-sender, batch-id: batch-id }
      {
        quantity-received: quantity-received,
        quantity-dispensed: u0,
        received-at: stacks-block-height,
        verified: true
      }
    )
    
    (map-set batches
      { batch-id: batch-id }
      (merge batch { status: STATUS_AT_PHARMACY })
    )
    
    (ok true)
  )
)

;; Dispense medication to patient
(define-public (dispense-medication
  (batch-id uint)
  (serial-number (string-ascii 50))
  (patient principal)
  (prescription-hash (buff 32))
)
  (let
    (
      (transaction-id (+ (var-get transaction-nonce) u1))
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
      (serial-data (unwrap! (map-get? batch-serials { batch-id: batch-id, serial-number: serial-number }) ERR_BATCH_NOT_FOUND))
      (pharmacy-inv (unwrap! (map-get? pharmacy-inventory { pharmacy: tx-sender, batch-id: batch-id }) ERR_UNAUTHORIZED))
    )
    (asserts! (not (get is-recalled batch)) ERR_RECALLED)
    (asserts! (<= stacks-block-height (get expiry-date batch)) ERR_EXPIRED)
    (asserts! (get is-valid serial-data) ERR_INVALID_STATUS)
    (asserts! (not (get is-dispensed serial-data)) ERR_ALREADY_DISPENSED)
    (asserts! (< (get quantity-dispensed pharmacy-inv) (get quantity-received pharmacy-inv)) ERR_INVALID_QUANTITY)
    
    ;; Record dispensing
    (map-set dispensing-records
      { transaction-id: transaction-id }
      {
        batch-id: batch-id,
        serial-number: serial-number,
        pharmacy: tx-sender,
        patient: patient,
        dispensed-at: stacks-block-height,
        prescription-hash: prescription-hash
      }
    )
    
    ;; Update serial status
    (map-set batch-serials
      { batch-id: batch-id, serial-number: serial-number }
      (merge serial-data {
        is-dispensed: true,
        dispensed-to: (some patient),
        dispensed-at: (some stacks-block-height)
      })
    )
    
    ;; Update pharmacy inventory
    (map-set pharmacy-inventory
      { pharmacy: tx-sender, batch-id: batch-id }
      (merge pharmacy-inv { quantity-dispensed: (+ (get quantity-dispensed pharmacy-inv) u1) })
    )
    
    ;; Update batch
    (map-set batches
      { batch-id: batch-id }
      (merge batch {
        remaining-quantity: (- (get remaining-quantity batch) u1),
        status: STATUS_DISPENSED
      })
    )
    
    (var-set transaction-nonce transaction-id)
    (ok transaction-id)
  )
)

;; Recall batch
(define-public (recall-batch (batch-id uint) (reason (string-ascii 200)))
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
    )
    (asserts! (or
      (is-eq tx-sender (get manufacturer batch))
      (is-eq tx-sender CONTRACT_OWNER)
    ) ERR_UNAUTHORIZED)
    
    (map-set batches
      { batch-id: batch-id }
      (merge batch {
        status: STATUS_RECALLED,
        is-recalled: true,
        recall-reason: (some reason)
      })
    )
    
    (ok true)
  )
)

;; Verify authenticity (public)
(define-public (verify-authenticity (batch-id uint) (serial-number (string-ascii 50)))
  (let
    (
      (batch (unwrap! (map-get? batches { batch-id: batch-id }) ERR_BATCH_NOT_FOUND))
      (serial-data (unwrap! (map-get? batch-serials { batch-id: batch-id, serial-number: serial-number }) ERR_BATCH_NOT_FOUND))
    )
    (ok {
      is-valid: (and (get is-valid serial-data) (not (get is-recalled batch))),
      is-expired: (> stacks-block-height (get expiry-date batch)),
      is-recalled: (get is-recalled batch),
      is-dispensed: (get is-dispensed serial-data)
    })
  )
)

;; Read-only functions

(define-read-only (get-batch (batch-id uint))
  (map-get? batches { batch-id: batch-id })
)

(define-read-only (get-serial-info (batch-id uint) (serial-number (string-ascii 50)))
  (map-get? batch-serials { batch-id: batch-id, serial-number: serial-number })
)

(define-read-only (get-distribution (batch-id uint) (sequence uint))
  (map-get? distribution-chain { batch-id: batch-id, sequence: sequence })
)

(define-read-only (get-pharmacy-inventory (pharmacy principal) (batch-id uint))
  (map-get? pharmacy-inventory { pharmacy: pharmacy, batch-id: batch-id })
)

(define-read-only (get-dispensing-record (transaction-id uint))
  (map-get? dispensing-records { transaction-id: transaction-id })
)

(define-read-only (get-manufacturer-info (manufacturer principal))
  (map-get? manufacturer-registry { manufacturer: manufacturer })
)

(define-read-only (get-verification-log (batch-id uint) (verifier principal))
  (map-get? verification-log { batch-id: batch-id, verifier: verifier })
)

(define-read-only (get-batch-count)
  (var-get batch-nonce)
)

(define-read-only (get-transaction-count)
  (var-get transaction-nonce)
)

;; title: medicine-batch-tracer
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

