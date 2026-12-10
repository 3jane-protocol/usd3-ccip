// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../script/HelperConfig.s.sol";
import {ILockBox, ILockReleasePool, IOwnable, IPool, ITokenAdminRegistry, Usd3Handoff} from "./Usd3Handoff.sol";

/// @title Usd3EthereumHandoff
/// @notice Ethereum handoff to the 24h timelock, three Safe transactions:
///           step 1: schedule the handoff and open operations
///           step 2 (>= 24h): pool.acceptOwnership(), lockBox.acceptOwnership(), TAR.acceptAdminRole(USD3).
///                            The lane stays closed.
///           step 3 (>= 24h, after the state check and Base step 2): TAR.setPool(USD3, pool) opens the lane.
/// @dev The lockbox moves to the 7d timelock later, in a separate handoff.
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script gnosis-txs/Usd3EthereumHandoff.s.sol --rpc-url $ETHEREUM_MAINNET_RPC_URL
contract Usd3EthereumHandoff is Usd3Handoff {
    ITokenAdminRegistry internal s_tar;
    address internal s_lockBox;

    /// @dev After step 2 the 24h timelock holds everything, but the lane must still be closed.
    function _afterStep2Simulation() internal view override {
        ITokenAdminRegistry.TokenConfig memory cfg = s_tar.getTokenConfig(USD3);
        require(cfg.administrator == TIMELOCK_24H, "SIM FAILED: 24h timelock does not administer USD3 after step 2");
        require(cfg.tokenPool == address(0), "SIM FAILED: lane open after step 2");
        require(IOwnable(s_lockBox).owner() == TIMELOCK_24H, "SIM FAILED: lockbox owner is not the 24h timelock");
        console.log("  after step 2: 24h owns pool + lockbox and administers USD3, no pool set - the lane is closed");
    }

    function run() external {
        require(block.chainid == ETHEREUM, "Ethereum only");
        s_hc = new HelperConfig();
        address pool = s_hc.getDeployedTokenPool(ETHEREUM);
        address lockBox = s_hc.getDeployedLockBox(ETHEREUM);
        ITokenAdminRegistry tar = ITokenAdminRegistry(s_hc.getNetworkConfig(ETHEREUM).tokenAdminRegistry);
        _requireCode(pool, "Ethereum pool");
        _requireCode(lockBox, "Ethereum lockbox");

        require(s_hc.getDeployedToken(ETHEREUM) == USD3, "store token is not USD3");
        require(IPool(pool).getToken() == USD3, "pool is not bound to USD3");
        require(ILockReleasePool(pool).getLockBox() == lockBox, "pool lockbox differs from the store");
        require(ILockBox(lockBox).getToken() == USD3, "lockbox is not bound to USD3");
        address[] memory callers = ILockBox(lockBox).getAllAuthorizedCallers();
        require(callers.length == 1 && callers[0] == pool, "lockbox authorized callers are not exactly [pool]");
        _requireLane(
            pool,
            s_hc.getNetworkConfig(BASE).chainSelector,
            s_hc.getDeployedTokenPool(BASE),
            s_hc.getDeployedToken(BASE)
        );
        // forge-lint: disable-next-line(unused-return) - the router is checked by the lane, not here
        (, address rateLimitAdmin, address feeAdmin) = IPool(pool).getDynamicConfig();
        require(rateLimitAdmin == SAFE && feeAdmin == SAFE, "pool rateLimitAdmin/feeAdmin are not the Safe");
        require(_pendingOwner(pool) == TIMELOCK_24H, "pool pending owner is not the 24h timelock");
        require(_pendingOwner(lockBox) == TIMELOCK_24H, "lockbox pending owner is not the 24h timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = tar.getTokenConfig(USD3);
        require(cfg.administrator == address(0), "USD3 already has a TAR administrator");
        require(cfg.pendingAdministrator == TIMELOCK_24H, "TAR pending administrator is not the 24h timelock");

        Plan memory plan;
        plan.handoff = _op("USD3-ethereum-handoff", 3);
        plan.handoff.targets[0] = pool;
        plan.handoff.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        plan.handoff.targets[1] = lockBox;
        plan.handoff.payloads[1] = abi.encodeCall(IOwnable.acceptOwnership, ());
        plan.handoff.targets[2] = address(tar);
        plan.handoff.payloads[2] = abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (USD3));
        plan.open = _op("USD3-ethereum-open", 1);
        plan.open.targets[0] = address(tar);
        plan.open.payloads[0] = abi.encodeCall(ITokenAdminRegistry.setPool, (USD3, pool));
        s_tar = tar;
        s_lockBox = lockBox;
        _writeAndSimulate("USD3-ethereum-handoff", plan);

        require(IOwnable(pool).owner() == TIMELOCK_24H, "SIM FAILED: pool owner is not the 24h timelock");
        cfg = tar.getTokenConfig(USD3);
        require(
            cfg.administrator == TIMELOCK_24H && cfg.pendingAdministrator == address(0) && cfg.tokenPool == pool,
            "SIM FAILED: TAR is not (24h timelock, none pending, pool)"
        );
        require(IOwnable(lockBox).owner() == TIMELOCK_24H, "SIM FAILED: lockbox owner is not the 24h timelock");
        callers = ILockBox(lockBox).getAllAuthorizedCallers();
        require(callers.length == 1 && callers[0] == pool, "SIM FAILED: lockbox authorized callers changed");
        console.log("[OK] 24h owns the pool and lockbox and administers USD3 (pointed at the pool)");
    }
}
