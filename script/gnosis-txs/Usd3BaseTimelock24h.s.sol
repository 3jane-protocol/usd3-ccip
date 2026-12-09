// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {ICrossChainToken, IOwnable, IPool, ITokenAdminRegistry, Usd3TimelockOp} from "./Usd3TimelockOp.sol";

/// @title Usd3BaseTimelock24h
/// @notice Base, 24h timelock: takes ownership of the USD3 BurnMint pool and the TokenAdminRegistry admin role for
///         Base USD3 (the deployer already registered the token and set the pool).
///
///           Step 1 (Safe): timelock.scheduleBatch(...)
///           Step 2 (Safe, >= 24h after step 1): timelock.executeBatch(...)
///           The timelock runs: pool.acceptOwnership(); TAR.acceptAdminRole(token)
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script script/gnosis-txs/Usd3BaseTimelock24h.s.sol --rpc-url $ETHEREUM_MAINNET_BASE_1_RPC_URL
contract Usd3BaseTimelock24h is Usd3TimelockOp {
    function run() external {
        require(block.chainid == BASE, "Base only");
        s_hc = new HelperConfig();
        address token = s_hc.getDeployedToken(BASE);
        address pool = s_hc.getDeployedTokenPool(BASE);
        ITokenAdminRegistry tar = ITokenAdminRegistry(s_hc.getNetworkConfig(BASE).tokenAdminRegistry);
        _requireCode(token, "Base token");
        _requireCode(pool, "Base pool");

        require(IPool(pool).getToken() == token, "pool is not bound to the store token");
        _requireLane(
            pool,
            s_hc.getNetworkConfig(ETHEREUM).chainSelector,
            s_hc.getDeployedTokenPool(ETHEREUM),
            s_hc.getDeployedToken(ETHEREUM)
        );
        (, address rateLimitAdmin, address feeAdmin) = IPool(pool).getDynamicConfig();
        require(rateLimitAdmin == SAFE && feeAdmin == SAFE, "pool rateLimitAdmin/feeAdmin are not the Safe");
        require(_pendingOwner(pool) == TIMELOCK_24H, "pool pending owner is not the 24h timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = tar.getTokenConfig(token);
        require(cfg.tokenPool == pool, "TAR does not point the token at the store pool");
        require(cfg.pendingAdministrator == TIMELOCK_24H, "TAR pending administrator is not the 24h timelock");
        require(ICrossChainToken(token).getCCIPAdmin() == TIMELOCK_24H, "token ccipAdmin is not the 24h timelock");

        Op memory op = _op("USD3-base-24h", TIMELOCK_24H, DELAY_24H, 2);
        op.targets[0] = pool;
        op.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        op.targets[1] = address(tar);
        op.payloads[1] = abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (token));
        _writeAndSimulate(op);

        require(IOwnable(pool).owner() == TIMELOCK_24H, "SIM FAILED: pool owner is not the 24h timelock");
        cfg = tar.getTokenConfig(token);
        require(cfg.administrator == TIMELOCK_24H, "SIM FAILED: TAR administrator is not the 24h timelock");
        require(cfg.pendingAdministrator == address(0), "SIM FAILED: TAR administrator transfer still pending");
        require(cfg.tokenPool == pool, "SIM FAILED: TAR pool changed");
        console.log("[OK] 24h timelock owns the pool and administers Base USD3 in the TAR");
    }
}
