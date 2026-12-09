---
name: DeployUpgradeableToken
script: script/deploy/DeployUpgradeableToken.s.sol
group: deploy
type: reference
modes: [eoa]
read_only: false
writes_onchain: true
destructive: false
---

# DeployUpgradeableToken

Deploys Chainlink's upgradeable, pausable BurnMint token behind an OpenZeppelin transparent proxy, with the proxy placed by CreateX CREATE3 so the token address depends only on the deployer and CREATE3_SALT_TAG: the same pair gives the same address on every chain.

## Inputs

| Env var | Description |
| --- | --- |
| `CREATE3_SALT_TAG` | See the script header. |
| `PROXY_ADMIN_OWNER` | See the script header. |
| `TOKEN_DECIMALS` | See the script header. |
| `TOKEN_MAX_SUPPLY` | See the script header. |
| `TOKEN_NAME` | See the script header. |
| `TOKEN_PRE_MINT` | See the script header. |
| `TOKEN_SYMBOL` | See the script header. |

## Reference

- Script: [`script/deploy/DeployUpgradeableToken.s.sol`](../../../script/deploy/DeployUpgradeableToken.s.sol)
- Modes: eoa
- Read-only: false | Writes on-chain: true | Destructive: false

_This page is generated from the script by `script/docs/gen-primitives.mjs`. Edit the script's
`@notice` for the description, or `docs/primitives/_meta.json` for the authored context; do not edit
this file by hand._
