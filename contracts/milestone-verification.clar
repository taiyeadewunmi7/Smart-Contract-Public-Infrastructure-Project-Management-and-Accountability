;; Milestone Completion Verification Contract
;; Verifies the completion of project milestones and triggers payments

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-PROJECT-NOT-FOUND (err u301))
(define-constant ERR-MILESTONE-NOT-FOUND (err u302))
(define-constant ERR-MILESTONE-EXISTS (err u303))
(define-constant ERR-INVALID-INPUT (err u304))
(define-constant ERR-ALREADY-COMPLETED (err u305))
(define-constant ERR-VERIFICATION-FAILED (err u306))

;; Data Variables
(define-data-var next-milestone-id uint u1)
(define-data-var next-verification-id uint u1)

;; Data Maps
(define-map project-milestones
  { milestone-id: uint }
  {
    project-id: uint,
    title: (string-ascii 100),
    description: (string-ascii 300),
    payment-amount: uint,
    due-date: uint,
    completion-criteria: (string-ascii 500),
    status: (string-ascii 20),
    created-at: uint
  }
)

(define-map milestone-verifications
  { verification-id: uint }
  {
    milestone-id: uint,
    verifier: principal,
    verification-result: bool,
    evidence-hash: (string-ascii 64),
    comments: (string-ascii 300),
    verified-at: uint
  }
)

(define-map milestone-completions
  { milestone-id: uint }
  {
    completed-by: principal,
    completion-date: uint,
    verification-count: uint,
    approved-verifications: uint,
    payment-released: bool
  }
)

(define-map authorized-verifiers
  { verifier: principal }
  { authorized: bool }
)

(define-map project-milestone-count
  { project-id: uint }
  { count: uint }
)

;; Authorization Functions
(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (ok (map-set authorized-verifiers { verifier: verifier } { authorized: true }))
  )
)

(define-private (is-authorized-verifier (caller principal))
  (or
    (is-eq caller CONTRACT-OWNER)
    (default-to false (get authorized (map-get? authorized-verifiers { verifier: caller })))
  )
)

;; Milestone Management Functions
(define-public (create-milestone
  (project-id uint)
  (title (string-ascii 100))
  (description (string-ascii 300))
  (payment-amount uint)
  (due-date uint)
  (completion-criteria (string-ascii 500)))
  (let
    (
      (milestone-id (var-get next-milestone-id))
      (current-count (default-to u0 (get count (map-get? project-milestone-count { project-id: project-id }))))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> (len title) u0) ERR-INVALID-INPUT)
    (asserts! (> payment-amount u0) ERR-INVALID-INPUT)
    (asserts! (> due-date block-height) ERR-INVALID-INPUT)

    (map-set project-milestones
      { milestone-id: milestone-id }
      {
        project-id: project-id,
        title: title,
        description: description,
        payment-amount: payment-amount,
        due-date: due-date,
        completion-criteria: completion-criteria,
        status: "pending",
        created-at: block-height
      }
    )

    (map-set project-milestone-count
      { project-id: project-id }
      { count: (+ current-count u1) }
    )

    (var-set next-milestone-id (+ milestone-id u1))
    (ok milestone-id)
  )
)

(define-public (submit-milestone-completion
  (milestone-id uint)
  (evidence-hash (string-ascii 64)))
  (let
    (
      (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
    )
    (asserts! (is-eq (get status milestone) "pending") ERR-ALREADY-COMPLETED)
    (asserts! (> (len evidence-hash) u0) ERR-INVALID-INPUT)

    ;; Update milestone status
    (map-set project-milestones
      { milestone-id: milestone-id }
      (merge milestone { status: "submitted" })
    )

    ;; Record completion submission
    (map-set milestone-completions
      { milestone-id: milestone-id }
      {
        completed-by: tx-sender,
        completion-date: block-height,
        verification-count: u0,
        approved-verifications: u0,
        payment-released: false
      }
    )

    (ok true)
  )
)

(define-public (verify-milestone
  (milestone-id uint)
  (verification-result bool)
  (evidence-hash (string-ascii 64))
  (comments (string-ascii 300)))
  (let
    (
      (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
      (completion (unwrap! (map-get? milestone-completions { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
      (verification-id (var-get next-verification-id))
      (new-verification-count (+ (get verification-count completion) u1))
      (new-approved-count (if verification-result
                            (+ (get approved-verifications completion) u1)
                            (get approved-verifications completion)))
    )
    (asserts! (is-authorized-verifier tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status milestone) "submitted") ERR-VERIFICATION-FAILED)

    ;; Record verification
    (map-set milestone-verifications
      { verification-id: verification-id }
      {
        milestone-id: milestone-id,
        verifier: tx-sender,
        verification-result: verification-result,
        evidence-hash: evidence-hash,
        comments: comments,
        verified-at: block-height
      }
    )

    ;; Update completion record
    (map-set milestone-completions
      { milestone-id: milestone-id }
      (merge completion {
        verification-count: new-verification-count,
        approved-verifications: new-approved-count
      })
    )

    ;; Check if milestone should be approved (need at least 2 verifications with majority approval)
    (if (and (>= new-verification-count u2) (> new-approved-count (/ new-verification-count u2)))
      (begin
        (map-set project-milestones
          { milestone-id: milestone-id }
          (merge milestone { status: "completed" })
        )
        (ok "milestone-approved")
      )
      (if (and (>= new-verification-count u2) (<= new-approved-count (/ new-verification-count u2)))
        (begin
          (map-set project-milestones
            { milestone-id: milestone-id }
            (merge milestone { status: "rejected" })
          )
          (ok "milestone-rejected")
        )
        (ok "verification-recorded")
      )
    )
  )
)

(define-public (release-milestone-payment (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
      (completion (unwrap! (map-get? milestone-completions { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status milestone) "completed") ERR-VERIFICATION-FAILED)
    (asserts! (not (get payment-released completion)) ERR-ALREADY-COMPLETED)

    (map-set milestone-completions
      { milestone-id: milestone-id }
      (merge completion { payment-released: true })
    )

    (ok (get payment-amount milestone))
  )
)

;; Read-only Functions
(define-read-only (get-milestone (milestone-id uint))
  (map-get? project-milestones { milestone-id: milestone-id })
)

(define-read-only (get-milestone-completion (milestone-id uint))
  (map-get? milestone-completions { milestone-id: milestone-id })
)

(define-read-only (get-verification (verification-id uint))
  (map-get? milestone-verifications { verification-id: verification-id })
)

(define-read-only (get-project-milestone-count (project-id uint))
  (default-to u0 (get count (map-get? project-milestone-count { project-id: project-id })))
)

(define-read-only (get-next-milestone-id)
  (var-get next-milestone-id)
)
