// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../script/HelperConfig.s.sol";
import {ILockBox, ILockReleasePool, IOwnable, IPool, ITokenAdminRegistry, Usd3Handoff} from "./Usd3Handoff.sol";

/// @title Usd3EthereumHandoff
/// @notice Ethereum handoff, three Safe transactions:
///           step 1: schedule both operations
///           step 2 (>= 24h): 24h timelock runs pool.acceptOwnership(), TAR.acceptAdminRole(USD3), TAR.setPool(USD3, pool).
///                   This opens the lane.
///           step 3 (>= 7d):  7d timelock runs lockBox.acceptOwnership()
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script gnosis-txs/Usd3EthereumHandoff.s.sol --rpc-url $ETHEREUM_MAINNET_RPC_URL
contract Usd3EthereumHandoff is Usd3Handoff {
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
        require(_pendingOwner(lockBox) == TIMELOCK_7D, "lockbox pending owner is not the 7d timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = tar.getTokenConfig(USD3);
        require(cfg.administrator == address(0), "USD3 already has a TAR administrator");
        require(cfg.pendingAdministrator == TIMELOCK_24H, "TAR pending administrator is not the 24h timelock");

        Op memory op24 = _op("USD3-ethereum-24h", TIMELOCK_24H, DELAY_24H, 3);
        op24.targets[0] = pool;
        op24.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        op24.targets[1] = address(tar);
        op24.payloads[1] = abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (USD3));
        op24.targets[2] = address(tar);
        op24.payloads[2] = abi.encodeCall(ITokenAdminRegistry.setPool, (USD3, pool));
        Op memory op7 = _op("USD3-ethereum-7d", TIMELOCK_7D, DELAY_7D, 1);
        op7.targets[0] = lockBox;
        op7.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        _writeAndSimulate("USD3-ethereum-handoff", op24, op7);

        require(IOwnable(pool).owner() == TIMELOCK_24H, "SIM FAILED: pool owner is not the 24h timelock");
        cfg = tar.getTokenConfig(USD3);
        require(
            cfg.administrator == TIMELOCK_24H && cfg.pendingAdministrator == address(0) && cfg.tokenPool == pool,
            "SIM FAILED: TAR is not (24h timelock, none pending, pool)"
        );
        require(IOwnable(lockBox).owner() == TIMELOCK_7D, "SIM FAILED: lockbox owner is not the 7d timelock");
        callers = ILockBox(lockBox).getAllAuthorizedCallers();
        require(callers.length == 1 && callers[0] == pool, "SIM FAILED: lockbox authorized callers changed");
        console.log("[OK] 24h owns the pool and administers USD3 (pointed at the pool); 7d owns the lockbox");
    }
}
