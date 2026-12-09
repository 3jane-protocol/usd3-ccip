// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {ILockReleasePool, IOwnable, IPool, ITokenAdminRegistry, Usd3TimelockOp} from "./Usd3TimelockOp.sol";

/// @title Usd3EthereumTimelock24h
/// @notice Ethereum, 24h timelock: takes ownership of the USD3 LockRelease pool and the TokenAdminRegistry admin
///         role for USD3, then points USD3 at the pool. Executing step 2 is what opens the lane.
///
///           Step 1 (Safe): timelock.scheduleBatch(...)
///           Step 2 (Safe, >= 24h after step 1): timelock.executeBatch(...)
///           The timelock runs: pool.acceptOwnership(); TAR.acceptAdminRole(USD3); TAR.setPool(USD3, pool)
///
/// @dev Chainlink's `proposeAdministrator(USD3, 24h timelock)` is needed only before step 2 executes; step 1
///      can be signed without it. Until it lands, the simulation stands in for it by pranking the TAR owner.
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script script/gnosis-txs/Usd3EthereumTimelock24h.s.sol --rpc-url $ETHEREUM_MAINNET_RPC_URL
contract Usd3EthereumTimelock24h is Usd3TimelockOp {
    address internal s_pool;
    ITokenAdminRegistry internal s_tar;

    function run() external {
        require(block.chainid == ETHEREUM, "Ethereum only");
        s_hc = new HelperConfig();
        s_pool = s_hc.getDeployedTokenPool(ETHEREUM);
        s_tar = ITokenAdminRegistry(s_hc.getNetworkConfig(ETHEREUM).tokenAdminRegistry);
        address lockBox = s_hc.getDeployedLockBox(ETHEREUM);
        _requireCode(s_pool, "Ethereum pool");

        require(s_hc.getDeployedToken(ETHEREUM) == USD3, "store token is not USD3");
        require(IPool(s_pool).getToken() == USD3, "pool is not bound to USD3");
        require(ILockReleasePool(s_pool).getLockBox() == lockBox, "pool lockbox differs from the store");
        _requireLane(
            s_pool,
            s_hc.getNetworkConfig(BASE).chainSelector,
            s_hc.getDeployedTokenPool(BASE),
            s_hc.getDeployedToken(BASE)
        );
        (, address rateLimitAdmin, address feeAdmin) = IPool(s_pool).getDynamicConfig();
        require(rateLimitAdmin == SAFE && feeAdmin == SAFE, "pool rateLimitAdmin/feeAdmin are not the Safe");
        require(_pendingOwner(s_pool) == TIMELOCK_24H, "pool pending owner is not the 24h timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = s_tar.getTokenConfig(USD3);
        require(cfg.administrator == address(0), "USD3 already has a TAR administrator");
        require(
            cfg.pendingAdministrator == TIMELOCK_24H || cfg.pendingAdministrator == address(0),
            "TAR pending administrator is neither the 24h timelock nor unset"
        );
        if (cfg.pendingAdministrator == address(0)) {
            console.log("NOTE: Chainlink's proposeAdministrator has not landed; it must before step 2 executes");
        }

        Op memory op = _op("USD3-ethereum-24h", TIMELOCK_24H, DELAY_24H, 3);
        op.targets[0] = s_pool;
        op.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        op.targets[1] = address(s_tar);
        op.payloads[1] = abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (USD3));
        op.targets[2] = address(s_tar);
        op.payloads[2] = abi.encodeCall(ITokenAdminRegistry.setPool, (USD3, s_pool));
        _writeAndSimulate(op);

        require(IOwnable(s_pool).owner() == TIMELOCK_24H, "SIM FAILED: pool owner is not the 24h timelock");
        cfg = s_tar.getTokenConfig(USD3);
        require(cfg.administrator == TIMELOCK_24H, "SIM FAILED: TAR administrator is not the 24h timelock");
        require(cfg.pendingAdministrator == address(0), "SIM FAILED: TAR administrator transfer still pending");
        require(cfg.tokenPool == s_pool, "SIM FAILED: TAR does not point USD3 at the pool");
        console.log("[OK] 24h timelock owns the pool, administers USD3 in the TAR, and USD3 points at the pool");
    }

    function _beforeExecuteSimulation() internal override {
        if (s_tar.getTokenConfig(USD3).pendingAdministrator == TIMELOCK_24H) return;
        console.log("SIMULATING Chainlink's proposeAdministrator(USD3, 24h timelock) as the TAR owner");
        vm.prank(s_tar.owner());
        s_tar.proposeAdministrator(USD3, TIMELOCK_24H);
    }
}
