;; SoilDAO - Blockchain Carbon Farming Rewards System
;; Incentivizes regenerative agriculture through verified carbon credits

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-input (err u104))
(define-constant err-insufficient-balance (err u105))
(define-constant err-farm-inactive (err u106))
(define-constant err-not-validator (err u107))
(define-constant err-already-voted (err u108))
(define-constant err-proposal-closed (err u109))
(define-constant err-measurement-too-soon (err u110))

;; Data Variables
(define-data-var farm-id-nonce uint u0)
(define-data-var measurement-id-nonce uint u0)
(define-data-var proposal-id-nonce uint u0)
(define-data-var carbon-credit-multiplier uint u100) ;; Credits per ton of CO2 sequestered
(define-data-var minimum-measurement-interval uint u2592000) ;; ~30 days in blocks
(define-data-var validator-count uint u0)

;; Data Maps

;; Farm Registry
(define-map farms
  { farm-id: uint }
  {
    owner: principal,
    location: (string-ascii 100),
    hectares: uint,
    baseline-carbon: uint, ;; metric tons per hectare * 100 for precision
    registration-height: uint,
    active: bool,
    last-measurement-height: uint
  }
)

;; Owner to Farm IDs mapping
(define-map owner-farms
  { owner: principal }
  { farm-ids: (list 50 uint) }
)

;; Carbon Measurements
(define-map measurements
  { measurement-id: uint }
  {
    farm-id: uint,
    carbon-content: uint, ;; metric tons per hectare * 100
    measurement-date: uint, ;; block height
    validator: principal,
    verified: bool,
    credits-issued: uint
  }
)

;; Farm Measurements History
(define-map farm-measurements
  { farm-id: uint }
  { measurement-ids: (list 100 uint) }
)

;; Carbon Credits Balance
(define-map carbon-balances
  { holder: principal }
  { balance: uint }
)

;; Validators Registry
(define-map validators
  { validator: principal }
  {
    approved: bool,
    total-verifications: uint,
    approval-height: uint
  }
)

;; Governance Proposals
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 50),
    description: (string-ascii 500),
    proposal-type: (string-ascii 20),
    target: (optional principal),
    value: uint,
    votes-for: uint,
    votes-against: uint,
    start-height: uint,
    end-height: uint,
    executed: bool,
    passed: bool
  }
)

;; Voting Records
(define-map votes
  { proposal-id: uint, voter: principal }
  { vote: bool, weight: uint }
)

;; Read-Only Functions

(define-read-only (get-farm (farm-id uint))
  (map-get? farms { farm-id: farm-id })
)

(define-read-only (get-owner-farms (owner principal))
  (default-to 
    { farm-ids: (list) }
    (map-get? owner-farms { owner: owner })
  )
)

(define-read-only (get-measurement (measurement-id uint))
  (map-get? measurements { measurement-id: measurement-id })
)

(define-read-only (get-farm-measurements (farm-id uint))
  (default-to
    { measurement-ids: (list) }
    (map-get? farm-measurements { farm-id: farm-id })
  )
)

(define-read-only (get-carbon-balance (holder principal))
  (default-to
    u0
    (get balance (map-get? carbon-balances { holder: holder }))
  )
)

(define-read-only (is-validator (address principal))
  (default-to
    false
    (get approved (map-get? validators { validator: address }))
  )
)

(define-read-only (get-validator-info (validator principal))
  (map-get? validators { validator: validator })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-carbon-multiplier)
  (var-get carbon-credit-multiplier)
)

(define-read-only (get-validator-count)
  (var-get validator-count)
)

(define-read-only (calculate-credits (baseline uint) (current uint) (hectares uint))
  (let
    (
      (carbon-increase (if (> current baseline) (- current baseline) u0))
      (total-sequestered (* carbon-increase hectares))
    )
    (/ (* total-sequestered (var-get carbon-credit-multiplier)) u100)
  )
)

;; Public Functions

;; Farm Management

(define-public (register-farm (location (string-ascii 100)) (hectares uint) (baseline-carbon uint))
  (let
    (
      (new-farm-id (+ (var-get farm-id-nonce) u1))
      (current-farms (get farm-ids (get-owner-farms tx-sender)))
      (current-height stacks-block-height)
    )
    (asserts! (> hectares u0) err-invalid-input)
    (asserts! (> baseline-carbon u0) err-invalid-input)
    
    ;; Create farm record
    (map-set farms
      { farm-id: new-farm-id }
      {
        owner: tx-sender,
        location: location,
        hectares: hectares,
        baseline-carbon: baseline-carbon,
        registration-height: current-height,
        active: true,
        last-measurement-height: current-height
      }
    )
    
    ;; Update owner's farm list
    (map-set owner-farms
      { owner: tx-sender }
      { farm-ids: (unwrap! (as-max-len? (append current-farms new-farm-id) u50) err-invalid-input) }
    )
    
    ;; Initialize measurement history
    (map-set farm-measurements
      { farm-id: new-farm-id }
      { measurement-ids: (list) }
    )
    
    ;; Increment nonce
    (var-set farm-id-nonce new-farm-id)
    
    (ok new-farm-id)
  )
)

(define-public (update-farm-status (farm-id uint) (active bool))
  (let
    (
      (farm (unwrap! (get-farm farm-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner farm)) err-unauthorized)
    
    (map-set farms
      { farm-id: farm-id }
      (merge farm { active: active })
    )
    
    (ok true)
  )
)

;; Carbon Measurement & Verification

(define-public (submit-measurement (farm-id uint) (carbon-content uint))
  (let
    (
      (farm (unwrap! (get-farm farm-id) err-not-found))
      (new-measurement-id (+ (var-get measurement-id-nonce) u1))
      (current-measurements (get measurement-ids (get-farm-measurements farm-id)))
      (current-height stacks-block-height)
      (blocks-since-last (- current-height (get last-measurement-height farm)))
    )
    (asserts! (is-eq tx-sender (get owner farm)) err-unauthorized)
    (asserts! (get active farm) err-farm-inactive)
    (asserts! (> carbon-content u0) err-invalid-input)
    (asserts! (>= blocks-since-last (var-get minimum-measurement-interval)) err-measurement-too-soon)
    
    ;; Create measurement record
    (map-set measurements
      { measurement-id: new-measurement-id }
      {
        farm-id: farm-id,
        carbon-content: carbon-content,
        measurement-date: current-height,
        validator: tx-sender,
        verified: false,
        credits-issued: u0
      }
    )
    
    ;; Update farm measurement history
    (map-set farm-measurements
      { farm-id: farm-id }
      { measurement-ids: (unwrap! (as-max-len? (append current-measurements new-measurement-id) u100) err-invalid-input) }
    )
    
    ;; Update farm's last measurement height
    (map-set farms
      { farm-id: farm-id }
      (merge farm { last-measurement-height: current-height })
    )
    
    ;; Increment nonce
    (var-set measurement-id-nonce new-measurement-id)
    
    (ok new-measurement-id)
  )
)

(define-public (verify-measurement (measurement-id uint))
  (let
    (
      (measurement (unwrap! (get-measurement measurement-id) err-not-found))
      (farm (unwrap! (get-farm (get farm-id measurement)) err-not-found))
      (credits (calculate-credits 
                 (get baseline-carbon farm)
                 (get carbon-content measurement)
                 (get hectares farm)))
      (current-balance (get-carbon-balance (get owner farm)))
    )
    (asserts! (is-validator tx-sender) err-not-validator)
    (asserts! (not (get verified measurement)) err-already-exists)
    
    ;; Update measurement as verified
    (map-set measurements
      { measurement-id: measurement-id }
      (merge measurement 
        {
          verified: true,
          validator: tx-sender,
          credits-issued: credits
        }
      )
    )
    
    ;; Issue carbon credits to farm owner
    (map-set carbon-balances
      { holder: (get owner farm) }
      { balance: (+ current-balance credits) }
    )
    
    ;; Update validator stats
    (match (get-validator-info tx-sender)
      validator-info
        (map-set validators
          { validator: tx-sender }
          (merge validator-info { total-verifications: (+ (get total-verifications validator-info) u1) })
        )
      true
    )
    
    (ok credits)
  )
)

;; Carbon Credit Management

(define-public (transfer-credits (recipient principal) (amount uint))
  (let
    (
      (sender-balance (get-carbon-balance tx-sender))
      (recipient-balance (get-carbon-balance recipient))
    )
    (asserts! (>= sender-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-input)
    
    ;; Update sender balance
    (map-set carbon-balances
      { holder: tx-sender }
      { balance: (- sender-balance amount) }
    )
    
    ;; Update recipient balance
    (map-set carbon-balances
      { holder: recipient }
      { balance: (+ recipient-balance amount) }
    )
    
    (ok true)
  )
)

(define-public (burn-credits (amount uint))
  (let
    (
      (sender-balance (get-carbon-balance tx-sender))
    )
    (asserts! (>= sender-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-input)
    
    ;; Reduce sender balance
    (map-set carbon-balances
      { holder: tx-sender }
      { balance: (- sender-balance amount) }
    )
    
    (ok true)
  )
)

;; Validator Management

(define-public (add-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (is-validator validator)) err-already-exists)
    
    (map-set validators
      { validator: validator }
      {
        approved: true,
        total-verifications: u0,
        approval-height: stacks-block-height
      }
    )
    
    (var-set validator-count (+ (var-get validator-count) u1))
    
    (ok true)
  )
)

(define-public (remove-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-validator validator) err-not-found)
    
    (match (get-validator-info validator)
      validator-info
        (begin
          (map-set validators
            { validator: validator }
            (merge validator-info { approved: false })
          )
          (var-set validator-count (- (var-get validator-count) u1))
          (ok true)
        )
      err-not-found
    )
  )
)

;; Governance

(define-public (create-proposal 
    (title (string-ascii 50)) 
    (description (string-ascii 500))
    (proposal-type (string-ascii 20))
    (target (optional principal))
    (value uint)
    (voting-period uint))
  (let
    (
      (new-proposal-id (+ (var-get proposal-id-nonce) u1))
      (proposer-balance (get-carbon-balance tx-sender))
      (current-height stacks-block-height)
    )
    (asserts! (> proposer-balance u100) err-insufficient-balance) ;; Minimum 100 credits to propose
    (asserts! (> voting-period u0) err-invalid-input)
    
    (map-set proposals
      { proposal-id: new-proposal-id }
      {
        proposer: tx-sender,
        title: title,
        description: description,
        proposal-type: proposal-type,
        target: target,
        value: value,
        votes-for: u0,
        votes-against: u0,
        start-height: current-height,
        end-height: (+ current-height voting-period),
        executed: false,
        passed: false
      }
    )
    
    (var-set proposal-id-nonce new-proposal-id)
    
    (ok new-proposal-id)
  )
)

(define-public (vote-on-proposal (proposal-id uint) (vote-for bool))
  (let
    (
      (proposal (unwrap! (get-proposal proposal-id) err-not-found))
      (voter-balance (get-carbon-balance tx-sender))
      (current-height stacks-block-height)
    )
    (asserts! (> voter-balance u0) err-insufficient-balance)
    (asserts! (<= current-height (get end-height proposal)) err-proposal-closed)
    (asserts! (is-none (get-vote proposal-id tx-sender)) err-already-voted)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      { vote: vote-for, weight: voter-balance }
    )
    
    ;; Update proposal vote counts
    (if vote-for
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { votes-for: (+ (get votes-for proposal) voter-balance) })
      )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal { votes-against: (+ (get votes-against proposal) voter-balance) })
      )
    )
    
    (ok true)
  )
)

(define-public (finalize-proposal (proposal-id uint))
  (let
    (
      (proposal (unwrap! (get-proposal proposal-id) err-not-found))
      (current-height stacks-block-height)
    )
    (asserts! (> current-height (get end-height proposal)) err-proposal-closed)
    (asserts! (not (get executed proposal)) err-already-exists)
    
    (let
      (
        (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
        (passed (> (get votes-for proposal) (get votes-against proposal)))
      )
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal
          {
            executed: true,
            passed: passed
          }
        )
      )
      
      (ok passed)
    )
  )
)

;; Administrative Functions

(define-public (set-carbon-multiplier (new-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-multiplier u0) err-invalid-input)
    (var-set carbon-credit-multiplier new-multiplier)
    (ok true)
  )
)

(define-public (set-minimum-interval (new-interval uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-interval u0) err-invalid-input)
    (var-set minimum-measurement-interval new-interval)
    (ok true)
  )
)


