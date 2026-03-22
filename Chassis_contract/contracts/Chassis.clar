;; Chassis - Vehicle Title and History Ledger
;; Tracks odometer snapshots, accident reports, and full ownership chain
;; from original lot/dealer to the current last owner.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-VEHICLE-EXISTS          (err u101))
(define-constant ERR-VEHICLE-NOT-FOUND       (err u102))
(define-constant ERR-NOT-CURRENT-OWNER       (err u103))
(define-constant ERR-ODOMETER-TOO-LOW        (err u104))
(define-constant ERR-VEHICLE-INACTIVE        (err u105))
(define-constant ERR-INVALID-VIN             (err u106))
(define-constant ERR-INVALID-ODOMETER        (err u107))
(define-constant ERR-TRANSFER-TO-SELF        (err u108))
(define-constant ERR-REPORT-NOT-FOUND        (err u109))
(define-constant ERR-SNAPSHOT-NOT-FOUND      (err u110))
(define-constant ERR-MAX-LENGTH-EXCEEDED     (err u111))

;; Role constants
(define-constant ROLE-ADMIN   u1)
(define-constant ROLE-AUDITOR u2)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var vehicle-nonce   uint u0)
(define-data-var odometer-nonce  uint u0)
(define-data-var accident-nonce  uint u0)
(define-data-var transfer-nonce  uint u0)

;; ============================================================
;; Data Maps
;; ============================================================

;; Primary vehicle record, keyed by internal vehicle-id
(define-map vehicles
  { vehicle-id: uint }
  {
    vin:           (string-ascii 17),   ;; 17-char VIN
    make:          (string-ascii 64),
    model:         (string-ascii 64),
    year:          uint,
    color:         (string-ascii 32),
    current-owner: principal,
    origin-lot:    principal,           ;; first dealer/lot that registered it
    title-state:   (string-ascii 16),   ;; e.g. "CLEAN", "SALVAGE", "REBUILT"
    is-active:     bool,
    registered-at: uint,               ;; stacks-block-height at registration
    last-updated:  uint
  }
)

;; Reverse lookup: VIN -> vehicle-id (ensures unique VINs)
(define-map vin-to-id
  { vin: (string-ascii 17) }
  { vehicle-id: uint }
)

;; Odometer snapshot records
(define-map odometer-snapshots
  { snapshot-id: uint }
  {
    vehicle-id:   uint,
    miles:        uint,
    recorded-by:  principal,           ;; who submitted the reading
    block-height: uint,
    source:       (string-ascii 64),   ;; e.g. "INSPECTION", "DEALER", "OWNER"
    notes:        (string-ascii 256)
  }
)

;; Index: vehicle-id -> list of snapshot IDs (up to 200 snapshots per vehicle)
(define-map vehicle-odometer-index
  { vehicle-id: uint }
  { snapshot-ids: (list 200 uint), count: uint }
)

;; Latest odometer reading per vehicle (for quick lookups and validation)
(define-map latest-odometer
  { vehicle-id: uint }
  { snapshot-id: uint, miles: uint, block-height: uint }
)

;; Accident / incident reports
(define-map accident-reports
  { report-id: uint }
  {
    vehicle-id:     uint,
    reported-by:    principal,
    severity:       (string-ascii 16),  ;; "MINOR", "MODERATE", "MAJOR", "TOTAL-LOSS"
    description:    (string-ascii 256),
    repair-cost:    uint,               ;; in micro-STX; 0 if unknown or not repaired
    odometer-miles: uint,               ;; odometer at time of incident
    block-height:   uint,
    is-verified:    bool,
    verified-by:    (optional principal)
  }
)

;; Index: vehicle-id -> list of report IDs (up to 100 reports per vehicle)
(define-map vehicle-accident-index
  { vehicle-id: uint }
  { report-ids: (list 100 uint), count: uint }
)

;; Ownership transfer history
(define-map ownership-transfers
  { transfer-id: uint }
  {
    vehicle-id:  uint,
    from-owner:  principal,
    to-owner:    principal,
    transfer-at: uint,    ;; stacks-block-height
    odometer:    uint,    ;; odometer reading at transfer
    notes:       (string-ascii 256)
  }
)

;; Index: vehicle-id -> list of transfer IDs (up to 100 transfers per vehicle)
(define-map vehicle-transfer-index
  { vehicle-id: uint }
  { transfer-ids: (list 100 uint), count: uint }
)

;; Privileged roles assigned by contract owner
(define-map roles
  { account: principal }
  { role: uint }
)

;; ============================================================
;; Private Helpers
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (has-role (account principal) (required-role uint))
  (match (map-get? roles { account: account })
    entry (is-eq (get role entry) required-role)
    false
  )
)

(define-private (is-admin (account principal))
  (or (is-eq account CONTRACT-OWNER) (has-role account ROLE-ADMIN))
)

(define-private (get-current-odometer (vehicle-id uint))
  (match (map-get? latest-odometer { vehicle-id: vehicle-id })
    entry (get miles entry)
    u0
  )
)

(define-private (next-vehicle-id)
  (let ((id (var-get vehicle-nonce)))
    (var-set vehicle-nonce (+ id u1))
    id
  )
)

(define-private (next-odometer-id)
  (let ((id (var-get odometer-nonce)))
    (var-set odometer-nonce (+ id u1))
    id
  )
)

(define-private (next-accident-id)
  (let ((id (var-get accident-nonce)))
    (var-set accident-nonce (+ id u1))
    id
  )
)

(define-private (next-transfer-id)
  (let ((id (var-get transfer-nonce)))
    (var-set transfer-nonce (+ id u1))
    id
  )
)

;; Append a snapshot-id to the vehicle odometer index
(define-private (append-snapshot-id (vehicle-id uint) (snapshot-id uint))
  (let (
    (existing     (default-to { snapshot-ids: (list), count: u0 }
                    (map-get? vehicle-odometer-index { vehicle-id: vehicle-id })))
    (updated-list (unwrap-panic
                    (as-max-len? (append (get snapshot-ids existing) snapshot-id) u200)))
  )
    (map-set vehicle-odometer-index { vehicle-id: vehicle-id }
      { snapshot-ids: updated-list, count: (+ (get count existing) u1) })
  )
)

;; Append a report-id to the vehicle accident index
(define-private (append-report-id (vehicle-id uint) (report-id uint))
  (let (
    (existing     (default-to { report-ids: (list), count: u0 }
                    (map-get? vehicle-accident-index { vehicle-id: vehicle-id })))
    (updated-list (unwrap-panic
                    (as-max-len? (append (get report-ids existing) report-id) u100)))
  )
    (map-set vehicle-accident-index { vehicle-id: vehicle-id }
      { report-ids: updated-list, count: (+ (get count existing) u1) })
  )
)

;; Append a transfer-id to the vehicle transfer index
(define-private (append-transfer-id (vehicle-id uint) (transfer-id uint))
  (let (
    (existing     (default-to { transfer-ids: (list), count: u0 }
                    (map-get? vehicle-transfer-index { vehicle-id: vehicle-id })))
    (updated-list (unwrap-panic
                    (as-max-len? (append (get transfer-ids existing) transfer-id) u100)))
  )
    (map-set vehicle-transfer-index { vehicle-id: vehicle-id }
      { transfer-ids: updated-list, count: (+ (get count existing) u1) })
  )
)

;; ============================================================
;; Admin Functions
;; ============================================================

;; Assign a role to an account (admin or auditor)
(define-public (assign-role (account principal) (role uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (or (is-eq role ROLE-ADMIN) (is-eq role ROLE-AUDITOR)) ERR-NOT-AUTHORIZED)
    (map-set roles { account: account } { role: role })
    (ok true)
  )
)

;; Revoke a role from an account
(define-public (revoke-role (account principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (map-delete roles { account: account })
    (ok true)
  )
)

;; Deactivate a vehicle (marks it inactive; e.g., destroyed or exported)
(define-public (deactivate-vehicle (vehicle-id uint))
  (let (
    (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle { is-active: false, last-updated: stacks-block-height }))
    (ok true)
  )
)

;; Update title state (e.g., CLEAN -> SALVAGE after a total loss)
(define-public (update-title-state (vehicle-id uint) (new-state (string-ascii 16)))
  (let (
    (vehicle (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle { title-state: new-state, last-updated: stacks-block-height }))
    (ok true)
  )
)

;; Admin verification of an accident report
(define-public (verify-accident-report (report-id uint))
  (let (
    (report (unwrap! (map-get? accident-reports { report-id: report-id }) ERR-REPORT-NOT-FOUND))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (map-set accident-reports { report-id: report-id }
      (merge report { is-verified: true, verified-by: (some tx-sender) }))
    (ok true)
  )
)

;; ============================================================
;; Vehicle Registration
;; ============================================================

;; Register a new vehicle. Caller becomes the origin-lot and initial owner.
(define-public (register-vehicle
    (vin         (string-ascii 17))
    (make        (string-ascii 64))
    (model       (string-ascii 64))
    (year        uint)
    (color       (string-ascii 32))
    (title-state (string-ascii 16))
    (init-miles  uint))
  (let (
    (vehicle-id  (next-vehicle-id))
    (snapshot-id (next-odometer-id))
  )
    ;; VIN must not already be registered
    (asserts! (is-none (map-get? vin-to-id { vin: vin })) ERR-VEHICLE-EXISTS)
    ;; Year sanity: must be after 1885 (first automobile) and no later than 2100
    (asserts! (and (> year u1885) (<= year u2100)) ERR-INVALID-VIN)

    ;; Store vehicle record
    (map-set vehicles { vehicle-id: vehicle-id }
      {
        vin:           vin,
        make:          make,
        model:         model,
        year:          year,
        color:         color,
        current-owner: tx-sender,
        origin-lot:    tx-sender,
        title-state:   title-state,
        is-active:     true,
        registered-at: stacks-block-height,
        last-updated:  stacks-block-height
      }
    )

    ;; Create VIN -> vehicle-id reverse lookup
    (map-set vin-to-id { vin: vin } { vehicle-id: vehicle-id })

    ;; Record initial odometer snapshot
    (map-set odometer-snapshots { snapshot-id: snapshot-id }
      {
        vehicle-id:   vehicle-id,
        miles:        init-miles,
        recorded-by:  tx-sender,
        block-height: stacks-block-height,
        source:       "REGISTRATION",
        notes:        "Initial odometer reading at registration"
      }
    )
    (append-snapshot-id vehicle-id snapshot-id)
    (map-set latest-odometer { vehicle-id: vehicle-id }
      { snapshot-id: snapshot-id, miles: init-miles, block-height: stacks-block-height })

    (ok vehicle-id)
  )
)

;; ============================================================
;; Odometer Snapshots
;; ============================================================

;; Record a new odometer reading. Must be >= the last known reading.
(define-public (add-odometer-reading
    (vehicle-id uint)
    (miles      uint)
    (source     (string-ascii 64))
    (notes      (string-ascii 256)))
  (let (
    (vehicle     (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
    (last-miles  (get-current-odometer vehicle-id))
    (snapshot-id (next-odometer-id))
  )
    (asserts! (get is-active vehicle) ERR-VEHICLE-INACTIVE)
    ;; Only the current owner or an admin can submit an odometer reading
    (asserts!
      (or (is-eq tx-sender (get current-owner vehicle)) (is-admin tx-sender))
      ERR-NOT-AUTHORIZED)
    ;; New reading must not roll back the odometer
    (asserts! (>= miles last-miles) ERR-ODOMETER-TOO-LOW)

    (map-set odometer-snapshots { snapshot-id: snapshot-id }
      {
        vehicle-id:   vehicle-id,
        miles:        miles,
        recorded-by:  tx-sender,
        block-height: stacks-block-height,
        source:       source,
        notes:        notes
      }
    )
    (append-snapshot-id vehicle-id snapshot-id)
    (map-set latest-odometer { vehicle-id: vehicle-id }
      { snapshot-id: snapshot-id, miles: miles, block-height: stacks-block-height })
    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle { last-updated: stacks-block-height }))

    (ok snapshot-id)
  )
)

;; ============================================================
;; Accident Reports
;; ============================================================

;; File an accident/incident report for a vehicle.
;; Anyone can file (e.g., insurance company, body shop, or owner).
;; Admins can later mark a report as verified.
(define-public (file-accident-report
    (vehicle-id     uint)
    (severity       (string-ascii 16))
    (description    (string-ascii 256))
    (repair-cost    uint)
    (odometer-miles uint))
  (let (
    (vehicle    (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
    (report-id  (next-accident-id))
    (last-miles (get-current-odometer vehicle-id))
  )
    (asserts! (get is-active vehicle) ERR-VEHICLE-INACTIVE)
    ;; Odometer at incident must be >= last recorded (no rollback)
    (asserts! (>= odometer-miles last-miles) ERR-ODOMETER-TOO-LOW)

    (map-set accident-reports { report-id: report-id }
      {
        vehicle-id:     vehicle-id,
        reported-by:    tx-sender,
        severity:       severity,
        description:    description,
        repair-cost:    repair-cost,
        odometer-miles: odometer-miles,
        block-height:   stacks-block-height,
        is-verified:    false,
        verified-by:    none
      }
    )
    (append-report-id vehicle-id report-id)
    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle { last-updated: stacks-block-height }))

    (ok report-id)
  )
)

;; ============================================================
;; Title Transfer / Ownership Chain
;; ============================================================

;; Transfer vehicle title to a new owner.
;; Only the current owner may initiate a transfer.
;; An odometer reading must be provided and must not roll back.
(define-public (transfer-title
    (vehicle-id uint)
    (new-owner  principal)
    (odometer   uint)
    (notes      (string-ascii 256)))
  (let (
    (vehicle     (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
    (last-miles  (get-current-odometer vehicle-id))
    (transfer-id (next-transfer-id))
    (snapshot-id (next-odometer-id))
  )
    (asserts! (get is-active vehicle) ERR-VEHICLE-INACTIVE)
    (asserts! (is-eq tx-sender (get current-owner vehicle)) ERR-NOT-CURRENT-OWNER)
    (asserts! (not (is-eq new-owner tx-sender)) ERR-TRANSFER-TO-SELF)
    ;; Odometer at transfer must be >= last recorded
    (asserts! (>= odometer last-miles) ERR-ODOMETER-TOO-LOW)

    ;; Record odometer snapshot at transfer
    (map-set odometer-snapshots { snapshot-id: snapshot-id }
      {
        vehicle-id:   vehicle-id,
        miles:        odometer,
        recorded-by:  tx-sender,
        block-height: stacks-block-height,
        source:       "TITLE-TRANSFER",
        notes:        "Odometer reading captured at ownership transfer"
      }
    )
    (append-snapshot-id vehicle-id snapshot-id)
    (map-set latest-odometer { vehicle-id: vehicle-id }
      { snapshot-id: snapshot-id, miles: odometer, block-height: stacks-block-height })

    ;; Record the ownership transfer
    (map-set ownership-transfers { transfer-id: transfer-id }
      {
        vehicle-id:  vehicle-id,
        from-owner:  tx-sender,
        to-owner:    new-owner,
        transfer-at: stacks-block-height,
        odometer:    odometer,
        notes:       notes
      }
    )
    (append-transfer-id vehicle-id transfer-id)

    ;; Update vehicle with new owner
    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle {
        current-owner: new-owner,
        last-updated:  stacks-block-height
      }))

    (ok transfer-id)
  )
)

;; Admin-initiated title transfer (e.g., court order, estate settlement)
(define-public (admin-transfer-title
    (vehicle-id uint)
    (new-owner  principal)
    (odometer   uint)
    (notes      (string-ascii 256)))
  (let (
    (vehicle     (unwrap! (map-get? vehicles { vehicle-id: vehicle-id }) ERR-VEHICLE-NOT-FOUND))
    (last-miles  (get-current-odometer vehicle-id))
    (transfer-id (next-transfer-id))
    (snapshot-id (next-odometer-id))
  )
    (asserts! (is-admin tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active vehicle) ERR-VEHICLE-INACTIVE)
    (asserts! (>= odometer last-miles) ERR-ODOMETER-TOO-LOW)

    (map-set odometer-snapshots { snapshot-id: snapshot-id }
      {
        vehicle-id:   vehicle-id,
        miles:        odometer,
        recorded-by:  tx-sender,
        block-height: stacks-block-height,
        source:       "ADMIN-TRANSFER",
        notes:        "Odometer reading captured at admin-initiated transfer"
      }
    )
    (append-snapshot-id vehicle-id snapshot-id)
    (map-set latest-odometer { vehicle-id: vehicle-id }
      { snapshot-id: snapshot-id, miles: odometer, block-height: stacks-block-height })

    (map-set ownership-transfers { transfer-id: transfer-id }
      {
        vehicle-id:  vehicle-id,
        from-owner:  (get current-owner vehicle),
        to-owner:    new-owner,
        transfer-at: stacks-block-height,
        odometer:    odometer,
        notes:       notes
      }
    )
    (append-transfer-id vehicle-id transfer-id)

    (map-set vehicles { vehicle-id: vehicle-id }
      (merge vehicle {
        current-owner: new-owner,
        last-updated:  stacks-block-height
      }))

    (ok transfer-id)
  )
)

;; ============================================================
;; Read-Only Functions
;; ============================================================

;; Get full vehicle record by internal ID
(define-read-only (get-vehicle (vehicle-id uint))
  (map-get? vehicles { vehicle-id: vehicle-id })
)

;; Resolve a VIN to the internal vehicle-id
(define-read-only (get-vehicle-id-by-vin (vin (string-ascii 17)))
  (map-get? vin-to-id { vin: vin })
)

;; Convenience: look up a vehicle directly by VIN
(define-read-only (get-vehicle-by-vin (vin (string-ascii 17)))
  (match (map-get? vin-to-id { vin: vin })
    id-entry (map-get? vehicles { vehicle-id: (get vehicle-id id-entry) })
    none
  )
)

;; Get a single odometer snapshot by ID
(define-read-only (get-odometer-snapshot (snapshot-id uint))
  (map-get? odometer-snapshots { snapshot-id: snapshot-id })
)

;; Get the latest odometer entry for a vehicle
(define-read-only (get-latest-odometer (vehicle-id uint))
  (map-get? latest-odometer { vehicle-id: vehicle-id })
)

;; Get all snapshot IDs recorded for a vehicle
(define-read-only (get-vehicle-odometer-index (vehicle-id uint))
  (default-to { snapshot-ids: (list), count: u0 }
    (map-get? vehicle-odometer-index { vehicle-id: vehicle-id }))
)

;; Get a single accident report by ID
(define-read-only (get-accident-report (report-id uint))
  (map-get? accident-reports { report-id: report-id })
)

;; Get all accident report IDs for a vehicle
(define-read-only (get-vehicle-accident-index (vehicle-id uint))
  (default-to { report-ids: (list), count: u0 }
    (map-get? vehicle-accident-index { vehicle-id: vehicle-id }))
)

;; Get a single ownership transfer record by ID
(define-read-only (get-ownership-transfer (transfer-id uint))
  (map-get? ownership-transfers { transfer-id: transfer-id })
)

;; Get all transfer IDs for a vehicle (the full ownership chain)
(define-read-only (get-vehicle-transfer-index (vehicle-id uint))
  (default-to { transfer-ids: (list), count: u0 }
    (map-get? vehicle-transfer-index { vehicle-id: vehicle-id }))
)

;; Count accident reports on record for a vehicle
(define-read-only (get-accident-count (vehicle-id uint))
  (get count
    (default-to { report-ids: (list), count: u0 }
      (map-get? vehicle-accident-index { vehicle-id: vehicle-id })))
)

;; Count ownership transfers for a vehicle
(define-read-only (get-transfer-count (vehicle-id uint))
  (get count
    (default-to { transfer-ids: (list), count: u0 }
      (map-get? vehicle-transfer-index { vehicle-id: vehicle-id })))
)

;; Count odometer snapshots for a vehicle
(define-read-only (get-snapshot-count (vehicle-id uint))
  (get count
    (default-to { snapshot-ids: (list), count: u0 }
      (map-get? vehicle-odometer-index { vehicle-id: vehicle-id })))
)

;; Check whether a principal is the current owner of a vehicle
(define-read-only (is-current-owner (vehicle-id uint) (account principal))
  (match (map-get? vehicles { vehicle-id: vehicle-id })
    vehicle (is-eq (get current-owner vehicle) account)
    false
  )
)

;; Get the role assigned to an account (none if no role)
(define-read-only (get-role (account principal))
  (map-get? roles { account: account })
)

;; Return global counters -- useful for off-chain indexers
(define-read-only (get-stats)
  {
    total-vehicles:  (var-get vehicle-nonce),
    total-snapshots: (var-get odometer-nonce),
    total-accidents: (var-get accident-nonce),
    total-transfers: (var-get transfer-nonce)
  }
)
