# BioForge

A synthetic asset protocol on the Stacks blockchain that provides exposure to the synthetic biology sector. Users deposit STX as collateral to mint sBIO, a fungible token tracking a weighted basket of synthetic biology assets. The protocol enforces overcollateralization, oracle-based pricing, and liquidation mechanics to maintain solvency.

---

## Features

- **sBIO Token (SIP-010):** A transferable fungible token representing a weighted index of synthetic biology assets.
- **Collateralized Debt Positions (CDPs):** Users lock STX to open positions and mint sBIO against them.
- **Weighted Asset Basket:** Up to 20 underlying assets, each with a configurable weight and dedicated price oracle.
- **Oracle Price Feeds:** Per-asset oracles and a global oracle whitelist keep index prices fresh. Prices older than 144 blocks (~24 hours) are rejected.
- **Liquidation Engine:** Undercollateralized positions (below 120% ratio) can be liquidated by third parties who receive a 5% STX bonus.
- **Fee Collection:** A 0.3% fee is applied on both mint and burn operations and routed to a configurable treasury address.
- **Cooldown Protection:** A 6-block cooldown between mint and burn operations prevents flash-loan arbitrage.
- **Admin Controls:** Contract owner can pause the protocol, update the treasury, manage oracle authorization, and configure the asset basket.

---

## Protocol Parameters

| Parameter | Value | Description |
|---|---|---|
| `PRECISION` | 1,000,000 | Fixed-point scale (6 decimals) |
| `MIN-COLLATERAL-RATIO` | 150% | Minimum ratio to mint or withdraw |
| `LIQUIDATION-RATIO` | 120% | Ratio below which a position is liquidatable |
| `LIQUIDATION-BONUS` | 5% | Bonus STX paid to liquidators |
| `MINT-FEE-RATE` | 0.3% | Fee charged on mint |
| `REDEEM-FEE-RATE` | 0.3% | Fee charged on burn |
| `MAX-ORACLE-AGE` | 144 blocks | Maximum age of a valid price (~24 hours) |
| `MAX-ASSETS` | 20 | Maximum assets in the basket |
| `COOLDOWN-BLOCKS` | 6 blocks | Required wait between mint and burn |

---

## Contract Functions

### Read-Only

#### `get-asset (asset-id uint)`
Returns the full record for a basket asset by its numeric ID, or `none` if not found.

#### `get-asset-by-symbol (symbol string-ascii 12)`
Looks up a basket asset by its ticker symbol. Returns the asset record or `none`.

#### `get-position (owner principal)`
Returns the raw CDP record for a given owner: collateral locked, synth minted, and last action block.

#### `get-position-details (owner principal)`
Returns an enriched position view including the current collateral ratio, liquidatability flag, and sBIO wallet balance.

#### `get-sbio-balance (holder principal)`
Returns the sBIO token balance of any principal.

#### `get-total-supply`
Returns the current total sBIO supply across all holders.

#### `get-index-price`
Computes the weighted average index price in USD scaled by `PRECISION`. Iterates over all registered assets and sums `price * weight / PRECISION` for each active asset.

#### `get-collateral-ratio (owner principal)`
Returns the collateral ratio of a position as `some(uint)` in `PRECISION` units (e.g., `1500000` = 150%), or `none` if no position exists.

#### `is-liquidatable (owner principal)`
Returns `true` if the position's collateral ratio is below `LIQUIDATION-RATIO`.

#### `max-mintable (collateral-stx uint)`
Returns the maximum sBIO tokens mintable for a hypothetical STX collateral amount, based on current prices and `MIN-COLLATERAL-RATIO`.

#### `get-protocol-stats`
Returns a summary tuple: total supply, lifetime minted, lifetime burned, accrued fees, asset count, index price, and pause state.

#### `is-authorized-oracle (oracle principal)`
Returns `true` if the given principal is on the global oracle whitelist.

#### `get-stx-usd-price`
Returns the current STX/USD price in `PRECISION` units. Stubbed at `500000` ($0.50). Replace with a live oracle before mainnet deployment.

#### `get-treasury`
Returns the current treasury principal address.

#### `get-protocol-fees`
Returns total sBIO fees accrued to the treasury over the contract lifetime.

#### `is-paused`
Returns the current pause state of the contract.

#### `get-asset-count`
Returns the number of registered assets.

#### `get-name` / `get-symbol` / `get-decimals` / `get-token-uri` / `get-balance`
SIP-010 metadata functions for the sBIO token.

---

### Public — Admin

#### `set-paused (paused bool)`
Pauses or unpauses all user-facing operations. Restricted to the contract owner.

#### `set-treasury (new-treasury principal)`
Updates the address that receives protocol fees. Restricted to the contract owner.

#### `set-oracle-authorization (oracle principal) (active bool)`
Adds or removes a principal from the global oracle whitelist. Restricted to the contract owner.

#### `register-asset (symbol string-ascii 12) (name string-ascii 64) (weight uint) (oracle principal)`
Registers a new synthetic biology asset in the basket. The asset starts inactive until its first price submission. Weights are in `PRECISION` units; all active asset weights should sum to `PRECISION` for a normalized index. Returns the new asset ID. Restricted to the contract owner.

#### `update-asset-weight (asset-id uint) (new-weight uint)`
Updates the basket weight of an existing asset. Restricted to the contract owner.

#### `set-asset-active (asset-id uint) (active bool)`
Activates or deactivates an asset in the basket without removing it. Inactive assets are excluded from index price computation and do not require fresh oracle prices. Restricted to the contract owner.

---

### Public — Oracle

#### `submit-price (asset-id uint) (price uint)`
Submits a fresh USD price for an asset in `PRECISION` units. The caller must be either the asset's designated oracle or a globally authorized oracle. Activates the asset on first successful submission. Emits a `price-updated` event.

---

### Public — Collateral

#### `deposit-collateral (amount uint)`
Transfers STX from the caller into the contract and credits their CDP. Creates a new position if one does not exist. Amount must be greater than zero.

#### `withdraw-collateral (amount uint)`
Withdraws STX from the caller's position back to their wallet. The resulting collateral ratio must remain at or above `MIN-COLLATERAL-RATIO`. Fails if no position exists or the withdrawal would breach the minimum ratio.

---

### Public — Minting

#### `mint-synth (amount uint)`
Mints `amount` sBIO against the caller's existing position. A 0.3% fee is deducted from the minted amount and issued directly to the treasury. The caller receives the net amount. Requires:
- An open position with sufficient STX collateral.
- All active asset prices to be fresh (within `MAX-ORACLE-AGE` blocks).
- The resulting collateral ratio to be at or above `MIN-COLLATERAL-RATIO`.

Returns the net sBIO tokens received.

---

### Public — Burning

#### `burn-synth (amount uint)`
Burns sBIO tokens to reduce the caller's outstanding debt. A 0.3% fee is transferred (not burned) to the treasury. Requires:
- The caller holds at least `amount` sBIO.
- The position has at least `amount` synth debt outstanding.
- At least `COOLDOWN-BLOCKS` blocks have elapsed since the position's last mint or burn.

Returns the net debt reduction applied to the position.

---

### Public — Liquidation

#### `liquidate (debtor principal) (synth-to-repay uint)`
Allows any caller to liquidate an undercollateralized position. The liquidator burns their sBIO to cover part or all of the debtor's outstanding debt, and receives equivalent STX collateral plus a 5% bonus. The repayment is capped at the debtor's total debt; the STX payout is capped at available collateral to handle insolvent positions. Self-liquidation is not permitted.

Returns the STX amount sent to the liquidator.

---

### Public — Transfer

#### `transfer (amount uint) (sender principal) (recipient principal) (memo optional buff 34)`
Standard SIP-010 transfer. The caller must be the sender. An optional memo is printed to the event log.

---

## Error Codes

| Code | Constant | Cause |
|---|---|---|
| u100 | `ERR-NOT-AUTHORIZED` | Caller is not permitted to perform this action |
| u101 | `ERR-PAUSED` | Contract is currently paused |
| u102 | `ERR-INVALID-AMOUNT` | Amount is zero or otherwise invalid |
| u103 | `ERR-INSUFFICIENT-BALANCE` | Caller lacks sufficient sBIO tokens |
| u104 | `ERR-INSUFFICIENT-COLLATERAL` | Withdrawal exceeds available collateral |
| u105 | `ERR-POSITION-NOT-FOUND` | No CDP exists for the caller |
| u106 | `ERR-BELOW-MIN-RATIO` | Action would breach minimum collateral ratio |
| u107 | `ERR-ORACLE-STALE` | One or more asset prices are too old |
| u108 | `ERR-ASSET-NOT-FOUND` | No asset exists for the given ID |
| u109 | `ERR-ASSET-EXISTS` | An asset with this symbol is already registered |
| u110 | `ERR-MAX-ASSETS` | The 20-asset basket limit has been reached |
| u111 | `ERR-ZERO-PRICE` | Price submission or index price is zero |
| u112 | `ERR-LIQUIDATION-NOT-ALLOWED` | Position is not below the liquidation threshold |
| u113 | `ERR-SELF-LIQUIDATION` | Caller attempted to liquidate their own position |
| u115 | `ERR-INVALID-RATIO` | Weight or ratio value is invalid |
| u116 | `ERR-COOLDOWN-ACTIVE` | Cooldown period since last action has not elapsed |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) 18+ (optional, for test scripts)
- [Stacks CLI](https://github.com/hirosystems/stacks.js) (for mainnet deployment)

### Setup

```bash
# Install Clarinet (macOS via Homebrew)
brew install clarinet

# Clone the repository
git clone https://github.com/your-org/bioforge.git
cd bioforge

# Verify the contract
clarinet check
```

### Running Tests

```bash
# Run all tests
clarinet test

# Run a specific test file
clarinet test tests/bioforge_test.ts
```

### Local Console

```bash
clarinet console
```

Within the console you can call any function interactively:

```clarity
(contract-call? .bioforge deposit-collateral u1000000)
(contract-call? .bioforge mint-synth u100000)
(contract-call? .bioforge get-protocol-stats)
```

---

## Deployment

### 1. Configure the Asset Basket

Before deployment, decide on the initial synthetic biology assets, their weights, and their oracle principals. All active asset weights should sum to `1000000` (`PRECISION`) for a normalized index.

### 2. Deploy to Testnet

```bash
clarinet deployments apply --testnet
```

Or use the Stacks CLI directly:

```bash
stx deploy_contract bioforge contracts/bioforge.clar \
  --network testnet \
  --fee 10000 \
  --nonce <your-nonce>
```

### 3. Initialize the Contract

After deployment, perform the following steps from the contract owner account:

```clarity
;; Register assets (repeat for each asset in the basket)
(contract-call? .bioforge register-asset "SYNBIO" "Synthetic Bio Index" u250000 'ORACLE-PRINCIPAL)

;; Authorize additional oracle principals if needed
(contract-call? .bioforge set-oracle-authorization 'ORACLE-PRINCIPAL true)

;; Oracles submit initial prices to activate each asset
(contract-call? .bioforge submit-price u0 u1500000)

;; Set treasury address
(contract-call? .bioforge set-treasury 'TREASURY-PRINCIPAL)
```

### 4. Replace the STX/USD Price Stub

The `get-stx-usd-price` function is hardcoded to `u500000` ($0.50). Before mainnet deployment, replace it with a call to a live on-chain price feed (such as a Redstone or Pyth oracle contract on Stacks) to ensure accurate collateral valuations.

### 5. Deploy to Mainnet

```bash
clarinet deployments apply --mainnet
```

Verify the deployment on the [Stacks Explorer](https://explorer.stacks.co) and confirm all assets are active and oracle prices are current before directing users to the protocol.

---

## Security Considerations

- **Oracle dependency:** The protocol's solvency depends entirely on accurate and timely price feeds. Stale or manipulated prices can lead to undercollateralization or unjust liquidations.
- **STX/USD stub:** The hardcoded STX price must be replaced before mainnet use.
- **Weight normalization:** The contract does not enforce that active asset weights sum to `PRECISION`. Operators must maintain this invariant manually when registering or updating assets.
- **Bad debt:** If a position's collateral value falls below the outstanding debt value before liquidation occurs, the shortfall is absorbed silently (the liquidator receives all remaining collateral). The protocol does not have a backstop mechanism.
- **Single owner:** All admin functions are gated to a single `CONTRACT-OWNER` constant set at deploy time. Consider a multisig deployment pattern for production.

---

## License

MIT