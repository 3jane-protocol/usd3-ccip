---
name: Usd3BaseTimelock24h
script: script/gnosis-txs/Usd3BaseTimelock24h.s.sol
group: gnosis-txs
type: reference
modes: [read]
read_only: true
writes_onchain: false
destructive: false
---

# Usd3BaseTimelock24h

Base, 24h timelock: takes ownership of the USD3 BurnMint pool and the TokenAdminRegistry admin role for Base USD3 (the deployer already registered the token and set the pool).

## Inputs

No environment inputs; resolves everything from the chain config and address registry.

## Reference

- Script: [`script/gnosis-txs/Usd3BaseTimelock24h.s.sol`](../../../script/gnosis-txs/Usd3BaseTimelock24h.s.sol)
- Modes: read
- Read-only: true | Writes on-chain: false | Destructive: false

_This page is generated from the script by `script/docs/gen-primitives.mjs`. Edit the script's
`@notice` for the description, or `docs/primitives/_meta.json` for the authored context; do not edit
this file by hand._
