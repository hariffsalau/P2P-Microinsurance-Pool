;; P2P Microinsurance Pool Smart Contract
;; A decentralized peer-to-peer insurance system for community risk sharing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-member (err u101))
(define-constant err-already-member (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-claim-not-found (err u105))
(define-constant err-claim-already-processed (err u106))
(define-constant err-insufficient-votes (err u107))
(define-constant err-already-voted (err u108))
(define-constant err-pool-not-found (err u109))
(define-constant err-invalid-premium (err u110))
(define-constant err-claim-too-large (err u111))
(define-constant err-member-suspended (err u112))
(define-constant err-invalid-input (err u113))

(define-constant min-premium u1000000) ;; 1 STX minimum
(define-constant max-claim-ratio u300) ;; Max 300% of member contribution
(define-constant min-approval-percentage u60) ;; 60% approval needed

;; Data Variables
(define-data-var pool-counter uint u0)
(define-data-var claim-counter uint u0)
(define-data-var total-pools-created uint u0)

;; Data Maps
(define-map pools
  { pool-id: uint }
  {
    name: (string-ascii 50),
    total-balance: uint,
    member-count: uint,
    premium-amount: uint,
    max-claim-amount: uint,
    active: bool,
    created-at: uint
  }
)

(define-map pool-members
  { pool-id: uint, member: principal }
  {
    contribution: uint,
    claims-made: uint,
    joined-at: uint,
    active: bool,
    reputation-score: uint
  }
)

(define-map claims
  { claim-id: uint }
  {
    pool-id: uint,
    claimant: principal,
    amount: uint,
    description: (string-ascii 200),
    votes-for: uint,
    votes-against: uint,
    total-voters: uint,
    status: (string-ascii 20),
    created-at: uint,
    processed-at: uint
  }
)

(define-map claim-votes
  { claim-id: uint, voter: principal }
  { vote: bool }
)

(define-map member-suspension
  { pool-id: uint, member: principal }
  { suspended: bool, reason: (string-ascii 100) }
)

;; Private validation functions
(define-private (validate-string-not-empty (str (string-ascii 50)))
  (> (len str) u0)
)

(define-private (validate-desc-not-empty (desc (string-ascii 200)))
  (> (len desc) u0)
)

(define-private (validate-reason-not-empty (reason (string-ascii 100)))
  (> (len reason) u0)
)

(define-private (validate-pool-id (pool-id uint))
  (and (> pool-id u0) (<= pool-id (var-get pool-counter)))
)

;; Read-only functions
(define-read-only (get-pool (pool-id uint))
  (map-get? pools { pool-id: pool-id })
)

(define-read-only (get-member-info (pool-id uint) (member principal))
  (map-get? pool-members { pool-id: pool-id, member: member })
)

(define-read-only (get-claim (claim-id uint))
  (map-get? claims { claim-id: claim-id })
)

(define-read-only (has-voted (claim-id uint) (voter principal))
  (is-some (map-get? claim-votes { claim-id: claim-id, voter: voter }))
)

(define-read-only (is-member (pool-id uint) (member principal))
  (match (get-member-info pool-id member)
    member-data (get active member-data)
    false
  )
)

(define-read-only (calculate-approval-rate (votes-for uint) (votes-against uint))
  (let ((total-votes (+ votes-for votes-against)))
    (if (is-eq total-votes u0)
      u0
      (/ (* votes-for u100) total-votes)
    )
  )
)

(define-read-only (get-pool-stats (pool-id uint))
  (match (get-pool pool-id)
    pool-data (ok {
      balance: (get total-balance pool-data),
      members: (get member-count pool-data),
      premium: (get premium-amount pool-data),
      active: (get active pool-data)
    })
    (err err-pool-not-found)
  )
)

;; Public functions
(define-public (create-pool (name (string-ascii 50)) (premium uint) (max-claim uint))
  (let (
    (new-pool-id (+ (var-get pool-counter) u1))
    (validated-name name)
    (validated-premium premium)
    (validated-max-claim max-claim)
  )
    (asserts! (validate-string-not-empty validated-name) err-invalid-input)
    (asserts! (>= validated-premium min-premium) err-invalid-premium)
    (asserts! (<= validated-max-claim (* validated-premium max-claim-ratio)) err-claim-too-large)
    (map-set pools
      { pool-id: new-pool-id }
      {
        name: validated-name,
        total-balance: u0,
        member-count: u0,
        premium-amount: validated-premium,
        max-claim-amount: validated-max-claim,
        active: true,
        created-at: block-height
      }
    )
    (var-set pool-counter new-pool-id)
    (var-set total-pools-created (+ (var-get total-pools-created) u1))
    (ok new-pool-id)
  )
)

(define-public (join-pool (pool-id uint))
  (let (
    (validated-pool-id pool-id)
    (pool (unwrap! (get-pool validated-pool-id) err-pool-not-found))
    (premium (get premium-amount pool))
  )
    (asserts! (validate-pool-id validated-pool-id) err-invalid-input)
    (asserts! (get active pool) err-pool-not-found)
    (asserts! (is-none (get-member-info validated-pool-id tx-sender)) err-already-member)
    (try! (stx-transfer? premium tx-sender (as-contract tx-sender)))
    (map-set pool-members
      { pool-id: validated-pool-id, member: tx-sender }
      {
        contribution: premium,
        claims-made: u0,
        joined-at: block-height,
        active: true,
        reputation-score: u100
      }
    )
    (map-set pools
      { pool-id: validated-pool-id }
      (merge pool {
        total-balance: (+ (get total-balance pool) premium),
        member-count: (+ (get member-count pool) u1)
      })
    )
    (ok true)
  )
)

(define-public (submit-claim (pool-id uint) (amount uint) (desc (string-ascii 200)))
  (let (
    (validated-pool-id pool-id)
    (validated-amount amount)
    (validated-desc desc)
    (pool (unwrap! (get-pool validated-pool-id) err-pool-not-found))
    (member-data (unwrap! (get-member-info validated-pool-id tx-sender) err-not-member))
    (new-claim-id (+ (var-get claim-counter) u1))
    (suspension (map-get? member-suspension { pool-id: validated-pool-id, member: tx-sender }))
  )
    (asserts! (validate-pool-id validated-pool-id) err-invalid-input)
    (asserts! (validate-desc-not-empty validated-desc) err-invalid-input)
    (asserts! (get active member-data) err-not-member)
    (asserts! (match suspension susp (not (get suspended susp)) true) err-member-suspended)
    (asserts! (<= validated-amount (get max-claim-amount pool)) err-claim-too-large)
    (asserts! (> validated-amount u0) err-invalid-amount)
    (map-set claims
      { claim-id: new-claim-id }
      {
        pool-id: validated-pool-id,
        claimant: tx-sender,
        amount: validated-amount,
        description: validated-desc,
        votes-for: u0,
        votes-against: u0,
        total-voters: u0,
        status: "pending",
        created-at: block-height,
        processed-at: u0
      }
    )
    (var-set claim-counter new-claim-id)
    (ok new-claim-id)
  )
)

(define-public (vote-on-claim (claim-id uint) (approve bool))
  (let (
    (validated-claim-id claim-id)
    (validated-approve approve)
    (claim (unwrap! (get-claim validated-claim-id) err-claim-not-found))
    (pool-id (get pool-id claim))
    (member-data (unwrap! (get-member-info pool-id tx-sender) err-not-member))
  )
    (asserts! (is-eq (get status claim) "pending") err-claim-already-processed)
    (asserts! (get active member-data) err-not-member)
    (asserts! (not (has-voted validated-claim-id tx-sender)) err-already-voted)
    (map-set claim-votes
      { claim-id: validated-claim-id, voter: tx-sender }
      { vote: validated-approve }
    )
    (map-set claims
      { claim-id: validated-claim-id }
      (merge claim {
        votes-for: (if validated-approve (+ (get votes-for claim) u1) (get votes-for claim)),
        votes-against: (if validated-approve (get votes-against claim) (+ (get votes-against claim) u1)),
        total-voters: (+ (get total-voters claim) u1)
      })
    )
    (ok true)
  )
)

(define-public (process-claim (claim-id uint))
  (let (
    (claim (unwrap! (get-claim claim-id) err-claim-not-found))
    (pool-id (get pool-id claim))
    (pool (unwrap! (get-pool pool-id) err-pool-not-found))
    (member-data (unwrap! (get-member-info pool-id (get claimant claim)) err-not-member))
    (approval-rate (calculate-approval-rate (get votes-for claim) (get votes-against claim)))
    (claim-amount (get amount claim))
  )
    (asserts! (is-eq (get status claim) "pending") err-claim-already-processed)
    (asserts! (>= (get total-voters claim) u3) err-insufficient-votes)
    (if (>= approval-rate min-approval-percentage)
      (begin
        (asserts! (>= (get total-balance pool) claim-amount) err-insufficient-balance)
        (try! (as-contract (stx-transfer? claim-amount tx-sender (get claimant claim))))
        (map-set pools
          { pool-id: pool-id }
          (merge pool { total-balance: (- (get total-balance pool) claim-amount) })
        )
        (map-set pool-members
          { pool-id: pool-id, member: (get claimant claim) }
          (merge member-data {
            claims-made: (+ (get claims-made member-data) u1),
            reputation-score: (if (> (get reputation-score member-data) u10) (- (get reputation-score member-data) u10) u0)
          })
        )
        (map-set claims
          { claim-id: claim-id }
          (merge claim { status: "approved", processed-at: block-height })
        )
        (ok true)
      )
      (begin
        (map-set claims
          { claim-id: claim-id }
          (merge claim { status: "rejected", processed-at: block-height })
        )
        (map-set pool-members
          { pool-id: pool-id, member: (get claimant claim) }
          (merge member-data {
            reputation-score: (if (< (get reputation-score member-data) u95) (+ (get reputation-score member-data) u5) u100)
          })
        )
        (ok false)
      )
    )
  )
)

(define-public (contribute-additional (pool-id uint) (amount uint))
  (let (
    (validated-pool-id pool-id)
    (validated-amount amount)
    (pool (unwrap! (get-pool validated-pool-id) err-pool-not-found))
    (member-data (unwrap! (get-member-info validated-pool-id tx-sender) err-not-member))
  )
    (asserts! (validate-pool-id validated-pool-id) err-invalid-input)
    (asserts! (> validated-amount u0) err-invalid-amount)
    (asserts! (get active member-data) err-not-member)
    (try! (stx-transfer? validated-amount tx-sender (as-contract tx-sender)))
    (map-set pool-members
      { pool-id: validated-pool-id, member: tx-sender }
      (merge member-data { contribution: (+ (get contribution member-data) validated-amount) })
    )
    (map-set pools
      { pool-id: validated-pool-id }
      (merge pool { total-balance: (+ (get total-balance pool) validated-amount) })
    )
    (ok true)
  )
)

(define-public (suspend-member (pool-id uint) (member principal) (reason (string-ascii 100)))
  (let (
    (validated-pool-id pool-id)
    (validated-member member)
    (validated-reason reason)
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (validate-pool-id validated-pool-id) err-invalid-input)
    (asserts! (validate-reason-not-empty validated-reason) err-invalid-input)
    (map-set member-suspension
      { pool-id: validated-pool-id, member: validated-member }
      { suspended: true, reason: validated-reason }
    )
    (ok true)
  )
)

(define-public (toggle-pool-status (pool-id uint))
  (let (
    (validated-pool-id pool-id)
    (pool (unwrap! (get-pool validated-pool-id) err-pool-not-found))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (validate-pool-id validated-pool-id) err-invalid-input)
    (map-set pools
      { pool-id: validated-pool-id }
      (merge pool { active: (not (get active pool)) })
    )
    (ok true)
  )
)