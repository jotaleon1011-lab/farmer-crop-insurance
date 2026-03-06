;; Farmer Crop Insurance Oracle
;; A decentralized insurance system using satellite weather data to trigger automatic payouts

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-invalid-policy (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-policy-not-found (err u104))
(define-constant err-policy-expired (err u105))
(define-constant err-policy-already-claimed (err u106))
(define-constant err-invalid-weather-data (err u107))
(define-constant err-oracle-not-registered (err u108))
(define-constant err-farmer-not-registered (err u109))
(define-constant err-invalid-amount (err u110))
(define-constant err-policy-not-active (err u111))
(define-constant err-claim-threshold-not-met (err u112))
(define-constant err-invalid-coordinates (err u113))
(define-constant err-invalid-duration (err u114))

;; Data Variables
(define-data-var policy-id-nonce uint u0)
(define-data-var weather-report-id-nonce uint u0)
(define-data-var total-policies-issued uint u0)
(define-data-var total-claims-paid uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var insurance-pool-balance uint u0)

;; Data Maps
(define-map farmers
  principal
  {
    registered: bool,
    balance: uint,
    total-policies: uint,
    total-claims: uint,
    registration-block: uint
  }
)

(define-map authorized-oracles
  principal
  {
    active: bool,
    reputation-score: uint,
    total-reports: uint,
    registration-block: uint
  }
)

(define-map insurance-policies
  uint
  {
    farmer: principal,
    crop-type: (string-ascii 50),
    latitude: int,
    longitude: int,
    coverage-amount: uint,
    premium-paid: uint,
    start-block: uint,
    end-block: uint,
    min-rainfall: uint,
    max-temperature: uint,
    max-wind-speed: uint,
    min-humidity: uint,
    status: (string-ascii 20),
    claimed: bool,
    payout-amount: uint
  }
)

(define-map weather-reports
  uint
  {
    oracle: principal,
    latitude: int,
    longitude: int,
    rainfall: uint,
    temperature: uint,
    wind-speed: uint,
    humidity: uint,
    report-block: uint,
    verified: bool
  }
)

(define-map policy-claims
  uint
  {
    policy-id: uint,
    weather-report-id: uint,
    claim-block: uint,
    payout-amount: uint,
    processed: bool
  }
)

(define-map farmer-policy-list
  { farmer: principal, index: uint }
  uint
)

;; Private Functions
(define-private (calculate-premium 
    (coverage uint) 
    (duration uint) 
    (risk-factor uint))
  (/ (* (* coverage duration) risk-factor) u100000)
)

(define-private (calculate-risk-factor 
    (min-rain uint) 
    (max-temp uint) 
    (max-wind uint))
  (+ (+ (/ u10000 (+ min-rain u1)) 
        (/ max-temp u10)) 
     (/ max-wind u5))
)

(define-private (check-weather-threshold 
    (policy-id uint) 
    (rainfall uint) 
    (temperature uint) 
    (wind-speed uint) 
    (humidity uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-id) false))
  )
    (or 
      (< rainfall (get min-rainfall policy))
      (> temperature (get max-temperature policy))
      (> wind-speed (get max-wind-speed policy))
      (< humidity (get min-humidity policy))
    )
  )
)

(define-private (is-policy-active (policy-id uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-id) false))
  )
    (and 
      (>= stacks-block-height (get start-block policy))
      (<= stacks-block-height (get end-block policy))
      (not (get claimed policy))
    )
  )
)

(define-private (calculate-payout 
    (coverage-amount uint) 
    (severity uint))
  (/ (* coverage-amount severity) u100)
)

(define-private (calculate-severity 
    (rainfall uint) 
    (min-rainfall uint) 
    (temperature uint) 
    (max-temperature uint))
  (let (
    (rain-deficit (if (< rainfall min-rainfall) 
                     (- min-rainfall rainfall) 
                     u0))
    (temp-excess (if (> temperature max-temperature) 
                    (- temperature max-temperature) 
                    u0))
  )
    (+ (/ (* rain-deficit u100) min-rainfall) 
       (/ (* temp-excess u100) max-temperature))
  )
)

(define-private (min-uint (a uint) (b uint))
  (if (< a b) a b)
)

;; Public Functions - Farmer Management
(define-public (register-farmer)
  (let (
    (farmer-data (map-get? farmers tx-sender))
  )
    (if (is-some farmer-data)
      (err err-not-authorized)
      (begin
        (map-set farmers tx-sender {
          registered: true,
          balance: u0,
          total-policies: u0,
          total-claims: u0,
          registration-block: stacks-block-height
        })
        (ok true)
      )
    )
  )
)

(define-public (deposit-funds (amount uint))
  (let (
    (farmer-data (unwrap! (map-get? farmers tx-sender) err-farmer-not-registered))
    (current-balance (get balance farmer-data))
  )
    (if (<= amount u0)
      err-invalid-amount
      (begin
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set farmers tx-sender 
          (merge farmer-data { balance: (+ current-balance amount) })
        )
        (ok true)
      )
    )
  )
)

(define-public (withdraw-funds (amount uint))
  (let (
    (farmer-data (unwrap! (map-get? farmers tx-sender) err-farmer-not-registered))
    (current-balance (get balance farmer-data))
  )
    (if (> amount current-balance)
      err-insufficient-balance
      (begin
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        (map-set farmers tx-sender 
          (merge farmer-data { balance: (- current-balance amount) })
        )
        (ok true)
      )
    )
  )
)

;; Public Functions - Policy Management
(define-public (create-insurance-policy
    (crop-type (string-ascii 50))
    (latitude int)
    (longitude int)
    (coverage-amount uint)
    (duration uint)
    (min-rainfall uint)
    (max-temperature uint)
    (max-wind-speed uint)
    (min-humidity uint))
  (let (
    (farmer-data (unwrap! (map-get? farmers tx-sender) err-farmer-not-registered))
    (policy-id (var-get policy-id-nonce))
    (risk-factor (calculate-risk-factor min-rainfall max-temperature max-wind-speed))
    (premium (calculate-premium coverage-amount duration risk-factor))
    (farmer-balance (get balance farmer-data))
  )
    (if (or (<= coverage-amount u0) (<= duration u0))
      err-invalid-amount
      (if (> premium farmer-balance)
        err-insufficient-balance
        (begin
          (map-set insurance-policies policy-id {
            farmer: tx-sender,
            crop-type: crop-type,
            latitude: latitude,
            longitude: longitude,
            coverage-amount: coverage-amount,
            premium-paid: premium,
            start-block: stacks-block-height,
            end-block: (+ stacks-block-height duration),
            min-rainfall: min-rainfall,
            max-temperature: max-temperature,
            max-wind-speed: max-wind-speed,
            min-humidity: min-humidity,
            status: "active",
            claimed: false,
            payout-amount: u0
          })
          (map-set farmer-policy-list 
            { farmer: tx-sender, index: (get total-policies farmer-data) } 
            policy-id
          )
          (map-set farmers tx-sender 
            (merge farmer-data {
              balance: (- farmer-balance premium),
              total-policies: (+ (get total-policies farmer-data) u1)
            })
          )
          (var-set policy-id-nonce (+ policy-id u1))
          (var-set total-policies-issued (+ (var-get total-policies-issued) u1))
          (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
          (var-set insurance-pool-balance (+ (var-get insurance-pool-balance) premium))
          (ok policy-id)
        )
      )
    )
  )
)

(define-public (cancel-policy (policy-id uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-id) err-policy-not-found))
    (farmer-data (unwrap! (map-get? farmers tx-sender) err-farmer-not-registered))
  )
    (if (not (is-eq tx-sender (get farmer policy)))
      err-not-authorized
      (if (get claimed policy)
        err-policy-already-claimed
        (if (< stacks-block-height (get start-block policy))
          (let (
            (refund (/ (* (get premium-paid policy) u90) u100))
          )
            (map-set insurance-policies policy-id 
              (merge policy { status: "cancelled" })
            )
            (map-set farmers tx-sender 
              (merge farmer-data { balance: (+ (get balance farmer-data) refund) })
            )
            (var-set insurance-pool-balance (- (var-get insurance-pool-balance) refund))
            (ok true)
          )
          err-policy-not-active
        )
      )
    )
  )
)

;; Public Functions - Oracle Management
(define-public (register-oracle)
  (if (is-eq tx-sender contract-owner)
    (begin
      (map-set authorized-oracles tx-sender {
        active: true,
        reputation-score: u100,
        total-reports: u0,
        registration-block: stacks-block-height
      })
      (ok true)
    )
    err-owner-only
  )
)

(define-public (authorize-oracle (oracle principal))
  (if (is-eq tx-sender contract-owner)
    (begin
      (map-set authorized-oracles oracle {
        active: true,
        reputation-score: u100,
        total-reports: u0,
        registration-block: stacks-block-height
      })
      (ok true)
    )
    err-owner-only
  )
)

(define-public (revoke-oracle (oracle principal))
  (if (is-eq tx-sender contract-owner)
    (let (
      (oracle-data (unwrap! (map-get? authorized-oracles oracle) err-oracle-not-registered))
    )
      (map-set authorized-oracles oracle 
        (merge oracle-data { active: false })
      )
      (ok true)
    )
    err-owner-only
  )
)

;; Public Functions - Weather Data Submission
(define-public (submit-weather-data
    (latitude int)
    (longitude int)
    (rainfall uint)
    (temperature uint)
    (wind-speed uint)
    (humidity uint))
  (let (
    (oracle-data (unwrap! (map-get? authorized-oracles tx-sender) err-oracle-not-registered))
    (report-id (var-get weather-report-id-nonce))
  )
    (if (not (get active oracle-data))
      err-not-authorized
      (begin
        (map-set weather-reports report-id {
          oracle: tx-sender,
          latitude: latitude,
          longitude: longitude,
          rainfall: rainfall,
          temperature: temperature,
          wind-speed: wind-speed,
          humidity: humidity,
          report-block: stacks-block-height,
          verified: true
        })
        (map-set authorized-oracles tx-sender 
          (merge oracle-data { 
            total-reports: (+ (get total-reports oracle-data) u1),
            reputation-score: (+ (get reputation-score oracle-data) u1)
          })
        )
        (var-set weather-report-id-nonce (+ report-id u1))
        (ok report-id)
      )
    )
  )
)

;; Public Functions - Claim Processing
(define-public (process-claim (policy-id uint) (weather-report-id uint))
  (let (
    (policy (unwrap! (map-get? insurance-policies policy-id) err-policy-not-found))
    (weather (unwrap! (map-get? weather-reports weather-report-id) err-invalid-weather-data))
    (farmer-data (unwrap! (map-get? farmers (get farmer policy)) err-farmer-not-registered))
    (threshold-met (check-weather-threshold 
                     policy-id 
                     (get rainfall weather) 
                     (get temperature weather) 
                     (get wind-speed weather) 
                     (get humidity weather)))
  )
    (if (not (is-policy-active policy-id))
      err-policy-not-active
      (if (not threshold-met)
        err-claim-threshold-not-met
        (let (
          (severity (calculate-severity 
                      (get rainfall weather) 
                      (get min-rainfall policy) 
                      (get temperature weather) 
                      (get max-temperature policy)))
          (payout (calculate-payout (get coverage-amount policy) (min-uint severity u100)))
        )
          (map-set insurance-policies policy-id 
            (merge policy {
              claimed: true,
              payout-amount: payout,
              status: "claimed"
            })
          )
          (map-set farmers (get farmer policy) 
            (merge farmer-data {
              balance: (+ (get balance farmer-data) payout),
              total-claims: (+ (get total-claims farmer-data) u1)
            })
          )
          (var-set total-claims-paid (+ (var-get total-claims-paid) u1))
          (var-set insurance-pool-balance (- (var-get insurance-pool-balance) payout))
          (ok payout)
        )
      )
    )
  )
)

;; Read-Only Functions
(define-read-only (get-farmer-info (farmer principal))
  (map-get? farmers farmer)
)

(define-read-only (get-policy-info (policy-id uint))
  (map-get? insurance-policies policy-id)
)

(define-read-only (get-weather-report (report-id uint))
  (map-get? weather-reports report-id)
)

(define-read-only (get-oracle-info (oracle principal))
  (map-get? authorized-oracles oracle)
)

(define-read-only (get-farmer-policy (farmer principal) (index uint))
  (map-get? farmer-policy-list { farmer: farmer, index: index })
)

(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies-issued),
    total-claims: (var-get total-claims-paid),
    total-premiums: (var-get total-premiums-collected),
    pool-balance: (var-get insurance-pool-balance)
  }
)

(define-read-only (is-farmer-registered (farmer principal))
  (is-some (map-get? farmers farmer))
)

(define-read-only (is-oracle-authorized (oracle principal))
  (match (map-get? authorized-oracles oracle)
    oracle-data (get active oracle-data)
    false
  )
)

(define-read-only (get-policy-status (policy-id uint))
  (match (map-get? insurance-policies policy-id)
    policy (get status policy)
    "not-found"
  )
)

(define-read-only (calculate-policy-premium
    (coverage-amount uint)
    (duration uint)
    (min-rainfall uint)
    (max-temperature uint)
    (max-wind-speed uint))
  (let (
    (risk-factor (calculate-risk-factor min-rainfall max-temperature max-wind-speed))
  )
    (calculate-premium coverage-amount duration risk-factor)
  )
)

;; title: crop-insurance-oracle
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

