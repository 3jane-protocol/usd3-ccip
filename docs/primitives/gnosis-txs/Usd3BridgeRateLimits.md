---
name: Usd3BridgeRateLimits
script: script/gnosis-txs/Usd3BridgeRateLimits.s.sol
group: gnosis-txs
type: reference
modes: [read]
read_only: true
writes_onchain: false
destructive: false
---

# Usd3BridgeRateLimits

Emergency bridge stop for the USD3 lane on the current chain: two direct Safe bundles (no timelock), as the pool's rateLimitAdmin.

## Inputs

No environment inputs; resolves everything from the chain config and address registry.

## Reference

- Script: [`script/gnosis-txs/Usd3BridgeRateLimits.s.sol`](../../../script/gnosis-txs/Usd3BridgeRateLimits.s.sol)
- Modes: read
- Read-only: true | Writes on-chain: false | Destructive: false

_This page is generated from the script by `script/docs/gen-primitives.mjs`. Edit the script's
`@notice` for the description, or `docs/primitives/_meta.json` for the authored context; do not edit
this file by hand._
