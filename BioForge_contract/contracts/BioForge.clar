;; BioForge - Synthetic Asset Contract for Synthetic Biology Sector Exposure
;; A protocol that allows users to mint, trade, and redeem synthetic tokens
;; tracking a basket of synthetic biology sector assets.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-PAUSED                  (err u101))
(define-constant ERR-INVALID-AMOUNT          (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE    (err u103))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u104))
(define-constant ERR-POSITION-NOT-FOUND      (err u105))
(define-constant ERR-BELOW-MIN-RATIO         (err u106))
(define-constant ERR-ORACLE-STALE            (err u107))
(define-constant ERR-ASSET-NOT-FOUND         (err u108))
(define-constant ERR-ASSET-EXISTS            (err u109))
(define-constant ERR-MAX-ASSETS              (err u110))
(define-constant ERR-ZERO-PRICE              (err u111))
(define-constant ERR-LIQUIDATION-NOT-ALLOWED (err u112))
(define-constant ERR-SELF-LIQUIDATION        (err u113))
(define-constant ERR-INVALID-RATIO           (err u115))
(define-constant ERR-COOLDOWN-ACTIVE         (err u116))

;; Protocol parameters (all rates expressed in PRECISION units)
(define-constant PRECISION            u1000000) ;; 6 decimal places
(define-constant MIN-COLLATERAL-RATIO u1500000) ;; 150%
(define-constant LIQUIDATION-RATIO    u1200000) ;; 120%
(define-constant LIQUIDATION-BONUS    u50000)   ;; 5% bonus for liquidators
(define-constant MINT-FEE-RATE        u3000)    ;; 0.3% mint fee
(define-constant REDEEM-FEE-RATE      u3000)    ;; 0.3% redeem fee
(define-constant MAX-ORACLE-AGE       u144)     ;; ~24 hours in Stacks blocks
(define-constant MAX-ASSETS           u20)
(define-constant COOLDOWN-BLOCKS      u6)       ;; blocks to wait between mint and burn

;; ============================================================
;; FUNGIBLE TOKEN - sBIO (Synthetic Biology Index Token)
;; ============================================================

(define-fungible-token sBIO)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var contract-paused   bool      false)
(define-data-var treasury-address  principal CONTRACT-OWNER)
(define-data-var total-fees-accrued uint     u0)
(define-data-var asset-count       uint      u0)
(define-data-var lifetime-minted   uint      u0)
(define-data-var lifetime-burned   uint      u0)

;; ============================================================
;; MAPS
;; ============================================================

;; Underlying synthetic biology assets tracked in the basket
(define-map bio-assets
  { asset-id: uint }
  {
    symbol:      (string-ascii 12),
    name:        (string-ascii 64),
    weight:      uint,        ;; weight in PRECISION units (all active weights should sum to PRECISION)
    price:       uint,        ;; latest price in USD * PRECISION
    price-block: uint,        ;; stacks-block-height when price was last updated
    oracle:      principal,   ;; authorized price feed for this asset
    active:      bool
  }
)

;; Reverse lookup: symbol -> asset-id
(define-map asset-symbol-index
  { symbol: (string-ascii 12) }
  { asset-id: uint }
)

;; Collateralized debt positions (one per user)
(define-map positions
  { owner: principal }
  {
    collateral-stx: uint,  ;; micro-STX locked as collateral
    synth-minted:   uint,  ;; sBIO tokens outstanding against this position
    last-action:    uint   ;; stacks-block-height of most recent mint/burn
  }
)

;; Global oracle whitelist (supplements per-asset oracle field)
(define-map authorized-oracles
  { oracle: principal }
  { active: bool }
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-asset (asset-id uint))
  (map-get? bio-assets { asset-id: asset-id })
)

(define-read-only (get-asset-by-symbol (symbol (string-ascii 12)))
  (match (map-get? asset-symbol-index { symbol: symbol })
    idx (map-get? bio-assets { asset-id: (get asset-id idx) })
    none
  )
)

(define-read-only (get-position (owner principal))
  (map-get? positions { owner: owner })
)

(define-read-only (get-sbio-balance (holder principal))
  (ft-get-balance sBIO holder)
)

(define-read-only (get-total-supply)
  (ft-get-supply sBIO)
)

(define-read-only (get-asset-count)
  (var-get asset-count)
)

(define-read-only (is-paused)
  (var-get contract-paused)
)

(define-read-only (get-treasury)
  (var-get treasury-address)
)

(define-read-only (get-protocol-fees)
  (var-get total-fees-accrued)
)

(define-read-only (is-authorized-oracle (oracle principal))
  (default-to false
    (get active (map-get? authorized-oracles { oracle: oracle }))
  )
)

;; Compute the weighted average basket price in USD * PRECISION
(define-read-only (get-index-price)
  (get total
    (fold accumulate-basket-price
      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9
            u10 u11 u12 u13 u14 u15 u16 u17 u18 u19)
      { total: u0, count: (var-get asset-count) }
    )
  )
)

;; Returns current STX/USD price in USD * PRECISION
;; Replace this stub with a live on-chain oracle feed before mainnet deployment.
(define-read-only (get-stx-usd-price)
  ;; Default: $0.50 per STX -> 500000 in PRECISION units
  u500000
)

;; Collateral ratio for a position expressed in PRECISION units
;; e.g. 1500000 = 150%
(define-read-only (get-collateral-ratio (owner principal))
  (match (map-get? positions { owner: owner })
    pos
      (let
        (
          (stx-price    (get-stx-usd-price))
          (index-price  (get-index-price))
          (col-usd      (/ (* (get collateral-stx pos) stx-price) PRECISION))
          (synth-usd    (/ (* (get synth-minted pos) index-price) PRECISION))
        )
        (if (is-eq synth-usd u0)
          (some u0)
          (some (/ (* col-usd PRECISION) synth-usd))
        )
      )
    none
  )
)

;; True when a position is below the liquidation threshold
(define-read-only (is-liquidatable (owner principal))
  (match (get-collateral-ratio owner)
    ratio (< ratio LIQUIDATION-RATIO)
    false
  )
)

;; Maximum sBIO tokens mintable for a given amount of STX collateral
(define-read-only (max-mintable (collateral-stx uint))
  (let
    (
      (stx-price   (get-stx-usd-price))
      (index-price (get-index-price))
    )
    (if (or (is-eq index-price u0) (is-eq stx-price u0))
      u0
      (/
        (/ (* collateral-stx stx-price) MIN-COLLATERAL-RATIO)
        (/ index-price PRECISION)
      )
    )
  )
)

;; Aggregate protocol statistics
(define-read-only (get-protocol-stats)
  {
    total-supply:  (ft-get-supply sBIO),
    lifetime-minted: (var-get lifetime-minted),
    lifetime-burned: (var-get lifetime-burned),
    protocol-fees: (var-get total-fees-accrued),
    asset-count:   (var-get asset-count),
    index-price:   (get-index-price),
    paused:        (var-get contract-paused)
  }
)

;; Full position details for a given owner
(define-read-only (get-position-details (owner principal))
  (match (map-get? positions { owner: owner })
    pos
      (some {
        collateral-stx:   (get collateral-stx pos),
        synth-minted:     (get synth-minted pos),
        last-action:      (get last-action pos),
        collateral-ratio: (get-collateral-ratio owner),
        liquidatable:     (is-liquidatable owner),
        sbio-balance:     (ft-get-balance sBIO owner)
      })
    none
  )
)

;; SIP-010 metadata helpers
(define-read-only (get-name)    (ok "BioForge Synthetic Biology Index"))
(define-read-only (get-symbol)  (ok "sBIO"))
(define-read-only (get-decimals) (ok u6))
(define-read-only (get-token-uri)
  (ok (some u"https://bioforge.protocol/token-metadata.json"))
)
(define-read-only (get-balance (account principal))
  (ok (ft-get-balance sBIO account))
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (accumulate-basket-price
    (idx uint)
    (acc { total: uint, count: uint })
  )
  (if (>= idx (get count acc))
    acc
    (match (map-get? bio-assets { asset-id: idx })
      asset
        (if (get active asset)
          {
            total: (+
                    (get total acc)
                    (/ (* (get price asset) (get weight asset)) PRECISION)
                   ),
            count: (get count acc)
          }
          acc
        )
      acc
    )
  )
)

;; Verify all active asset prices were updated within MAX-ORACLE-AGE blocks
(define-private (validate-prices)
  (get valid
    (fold check-price-freshness
      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9
            u10 u11 u12 u13 u14 u15 u16 u17 u18 u19)
      { valid: true, count: (var-get asset-count) }
    )
  )
)

(define-private (check-price-freshness
    (idx uint)
    (acc { valid: bool, count: uint })
  )
  (if (or (not (get valid acc)) (>= idx (get count acc)))
    acc
    (match (map-get? bio-assets { asset-id: idx })
      asset
        (if (not (get active asset))
          acc  ;; inactive assets do not require fresh prices
          (if (is-eq (get price-block asset) u0)
            { valid: false, count: (get count acc) }   ;; never priced
            (if (<= (- stacks-block-height (get price-block asset)) MAX-ORACLE-AGE)
              acc
              { valid: false, count: (get count acc) } ;; price too old
            )
          )
        )
      acc
    )
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused paused)
    (print { event: "paused-updated", paused: paused })
    (ok paused)
  )
)

(define-public (set-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set treasury-address new-treasury)
    (print { event: "treasury-updated", treasury: new-treasury })
    (ok new-treasury)
  )
)

(define-public (set-oracle-authorization (oracle principal) (active bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-oracles { oracle: oracle } { active: active })
    (print { event: "oracle-auth-updated", oracle: oracle, active: active })
    (ok active)
  )
)

;; Register a new synthetic biology asset in the basket
(define-public (register-asset
    (symbol  (string-ascii 12))
    (name    (string-ascii 64))
    (weight  uint)
    (oracle  principal)
  )
  (let
    (
      (id (var-get asset-count))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (< id MAX-ASSETS) ERR-MAX-ASSETS)
    (asserts! (is-none (map-get? asset-symbol-index { symbol: symbol })) ERR-ASSET-EXISTS)
    (asserts! (> weight u0) ERR-INVALID-AMOUNT)
    (map-set bio-assets
      { asset-id: id }
      {
        symbol:      symbol,
        name:        name,
        weight:      weight,
        price:       u0,
        price-block: u0,
        oracle:      oracle,
        active:      false   ;; inactive until first price submission
      }
    )
    (map-set asset-symbol-index { symbol: symbol } { asset-id: id })
    (var-set asset-count (+ id u1))
    (print { event: "asset-registered", asset-id: id, symbol: symbol, name: name, weight: weight })
    (ok id)
  )
)

;; Update an asset's basket weight
(define-public (update-asset-weight (asset-id uint) (new-weight uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> new-weight u0) ERR-INVALID-AMOUNT)
    (match (map-get? bio-assets { asset-id: asset-id })
      asset
        (begin
          (map-set bio-assets { asset-id: asset-id } (merge asset { weight: new-weight }))
          (print { event: "asset-weight-updated", asset-id: asset-id, weight: new-weight })
          (ok new-weight)
        )
      ERR-ASSET-NOT-FOUND
    )
  )
)

;; Activate or deactivate an asset in the basket
(define-public (set-asset-active (asset-id uint) (active bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (match (map-get? bio-assets { asset-id: asset-id })
      asset
        (begin
          (map-set bio-assets { asset-id: asset-id } (merge asset { active: active }))
          (print { event: "asset-active-updated", asset-id: asset-id, active: active })
          (ok active)
        )
      ERR-ASSET-NOT-FOUND
    )
  )
)

;; ============================================================
;; ORACLE PRICE FEED
;; ============================================================

;; Submit a fresh price for a basket asset
;; Caller must be the asset-specific oracle or a globally authorized oracle
(define-public (submit-price (asset-id uint) (price uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> price u0) ERR-ZERO-PRICE)
    (match (map-get? bio-assets { asset-id: asset-id })
      asset
        (begin
          (asserts!
            (or
              (is-eq tx-sender (get oracle asset))
              (is-authorized-oracle tx-sender)
            )
            ERR-NOT-AUTHORIZED
          )
          (map-set bio-assets
            { asset-id: asset-id }
            (merge asset
              {
                price:       price,
                price-block: stacks-block-height,
                active:      true
              }
            )
          )
          (print
            {
              event:    "price-updated",
              asset-id: asset-id,
              price:    price,
              block:    stacks-block-height
            }
          )
          (ok price)
        )
      ERR-ASSET-NOT-FOUND
    )
  )
)

;; ============================================================
;; COLLATERAL MANAGEMENT
;; ============================================================

;; Lock STX as collateral to open or top-up a position
(define-public (deposit-collateral (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (match (map-get? positions { owner: tx-sender })
      pos
        (map-set positions
          { owner: tx-sender }
          (merge pos { collateral-stx: (+ (get collateral-stx pos) amount) })
        )
      ;; New position
      (map-set positions
        { owner: tx-sender }
        {
          collateral-stx: amount,
          synth-minted:   u0,
          last-action:    stacks-block-height
        }
      )
    )
    (print { event: "collateral-deposited", user: tx-sender, amount: amount })
    (ok amount)
  )
)

;; Withdraw excess STX collateral while keeping ratio above minimum
(define-public (withdraw-collateral (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (match (map-get? positions { owner: tx-sender })
      pos
        (let
          (
            (new-collateral (- (get collateral-stx pos) amount))
            (stx-price      (get-stx-usd-price))
            (index-price    (get-index-price))
            (synth-usd      (/ (* (get synth-minted pos) index-price) PRECISION))
            (new-col-usd    (/ (* new-collateral stx-price) PRECISION))
            ;; If no debt outstanding, withdrawal is always safe
            (new-ratio      (if (is-eq synth-usd u0)
                              (+ MIN-COLLATERAL-RATIO u1)
                              (/ (* new-col-usd PRECISION) synth-usd)
                            ))
          )
          (asserts! (>= (get collateral-stx pos) amount) ERR-INSUFFICIENT-COLLATERAL)
          (asserts! (>= new-ratio MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-RATIO)
          (map-set positions
            { owner: tx-sender }
            (merge pos { collateral-stx: new-collateral })
          )
          (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
          (print { event: "collateral-withdrawn", user: tx-sender, amount: amount })
          (ok amount)
        )
      ERR-POSITION-NOT-FOUND
    )
  )
)

;; ============================================================
;; MINTING
;; ============================================================

;; Mint sBIO tokens against locked collateral
;; Caller must already have an open position with sufficient STX deposited
(define-public (mint-synth (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (validate-prices) ERR-ORACLE-STALE)
    (match (map-get? positions { owner: tx-sender })
      pos
        (let
          (
            (stx-price       (get-stx-usd-price))
            (index-price     (get-index-price))
            (fee-amount      (/ (* amount MINT-FEE-RATE) PRECISION))
            (net-minted      (- amount fee-amount))
            (new-synth-total (+ (get synth-minted pos) amount))
            (col-usd         (/ (* (get collateral-stx pos) stx-price) PRECISION))
            (synth-usd       (/ (* new-synth-total index-price) PRECISION))
            (new-ratio       (if (is-eq synth-usd u0)
                               (+ MIN-COLLATERAL-RATIO u1)
                               (/ (* col-usd PRECISION) synth-usd)
                             ))
          )
          (asserts! (> index-price u0) ERR-ZERO-PRICE)
          (asserts! (>= new-ratio MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-RATIO)
          (map-set positions
            { owner: tx-sender }
            (merge pos
              {
                synth-minted: new-synth-total,
                last-action:  stacks-block-height
              }
            )
          )
          (try! (ft-mint? sBIO net-minted tx-sender))
          (try! (ft-mint? sBIO fee-amount (var-get treasury-address)))
          (var-set total-fees-accrued (+ (var-get total-fees-accrued) fee-amount))
          (var-set lifetime-minted    (+ (var-get lifetime-minted) amount))
          (print
            {
              event:      "synth-minted",
              user:       tx-sender,
              amount:     amount,
              net-minted: net-minted,
              fee:        fee-amount
            }
          )
          (ok net-minted)
        )
      ERR-POSITION-NOT-FOUND
    )
  )
)

;; ============================================================
;; BURNING / REDEMPTION
;; ============================================================

;; Burn sBIO tokens to reduce outstanding debt
;; A cooldown period after the last mint prevents flash-loan arbitrage
(define-public (burn-synth (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (match (map-get? positions { owner: tx-sender })
      pos
        (let
          (
            (fee-amount   (/ (* amount REDEEM-FEE-RATE) PRECISION))
            (debt-reduced (- amount fee-amount))
          )
          (asserts! (>= (get synth-minted pos) amount) ERR-INSUFFICIENT-BALANCE)
          (asserts! (>= (ft-get-balance sBIO tx-sender) amount) ERR-INSUFFICIENT-BALANCE)
          (asserts!
            (>= (- stacks-block-height (get last-action pos)) COOLDOWN-BLOCKS)
            ERR-COOLDOWN-ACTIVE
          )
          ;; Burn net tokens from user; route fee to treasury
          (try! (ft-burn? sBIO debt-reduced tx-sender))
          (try! (ft-transfer? sBIO fee-amount tx-sender (var-get treasury-address)))
          (map-set positions
            { owner: tx-sender }
            (merge pos
              {
                synth-minted: (- (get synth-minted pos) amount),
                last-action:  stacks-block-height
              }
            )
          )
          (var-set total-fees-accrued (+ (var-get total-fees-accrued) fee-amount))
          (var-set lifetime-burned    (+ (var-get lifetime-burned) amount))
          (print
            {
              event:        "synth-burned",
              user:         tx-sender,
              amount:       amount,
              debt-reduced: debt-reduced,
              fee:          fee-amount
            }
          )
          (ok debt-reduced)
        )
      ERR-POSITION-NOT-FOUND
    )
  )
)

;; ============================================================
;; LIQUIDATION
;; ============================================================

;; Liquidate an undercollateralized position
;; The liquidator supplies sBIO to cover part or all of the debt
;; and receives the equivalent STX collateral plus a liquidation bonus
(define-public (liquidate (debtor principal) (synth-to-repay uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> synth-to-repay u0) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq tx-sender debtor)) ERR-SELF-LIQUIDATION)
    (asserts! (is-liquidatable debtor) ERR-LIQUIDATION-NOT-ALLOWED)
    (match (map-get? positions { owner: debtor })
      pos
        (let
          (
            (stx-price    (get-stx-usd-price))
            (index-price  (get-index-price))
            ;; Cap repayment at total outstanding debt
            (actual-repay (if (> synth-to-repay (get synth-minted pos))
                            (get synth-minted pos)
                            synth-to-repay
                          ))
            ;; USD value of synth being repaid
            (synth-usd        (/ (* actual-repay index-price) PRECISION))
            ;; STX equivalent of repaid synth at current price
            (stx-for-synth    (/ (* synth-usd PRECISION) stx-price))
            ;; Liquidation bonus awarded to the liquidator
            (stx-bonus        (/ (* stx-for-synth LIQUIDATION-BONUS) PRECISION))
            (stx-to-liquidator (+ stx-for-synth stx-bonus))
            ;; Cap payout at available collateral (absorbs bad debt edge-case)
            (stx-payout       (if (> stx-to-liquidator (get collateral-stx pos))
                                (get collateral-stx pos)
                                stx-to-liquidator
                              ))
          )
          (asserts! (>= (ft-get-balance sBIO tx-sender) actual-repay) ERR-INSUFFICIENT-BALANCE)
          ;; Burn synth from liquidator
          (try! (ft-burn? sBIO actual-repay tx-sender))
          ;; Send collateral STX to liquidator
          (try! (as-contract (stx-transfer? stx-payout tx-sender tx-sender)))
          ;; Update debtor's position
          (map-set positions
            { owner: debtor }
            (merge pos
              {
                synth-minted:   (- (get synth-minted pos) actual-repay),
                collateral-stx: (- (get collateral-stx pos) stx-payout)
              }
            )
          )
          (print
            {
              event:        "liquidation",
              liquidator:   tx-sender,
              debtor:       debtor,
              synth-repaid: actual-repay,
              stx-received: stx-payout
            }
          )
          (ok stx-payout)
        )
      ERR-POSITION-NOT-FOUND
    )
  )
)

;; ============================================================
;; sBIO TOKEN TRANSFER (SIP-010)
;; ============================================================

(define-public (transfer
    (amount    uint)
    (sender    principal)
    (recipient principal)
    (memo      (optional (buff 34)))
  )
  (begin
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (match memo m (begin (print m) true) true)
    (ft-transfer? sBIO amount sender recipient)
  )
)
