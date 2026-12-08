// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {ILockBox, IOwnable, Usd3TimelockOp} from "./Usd3TimelockOp.sol";

/// @title Usd3EthereumTimelock7d
/// @notice Ethereum, 7d timelock: takes ownership of the USD3 lockbox. The lockbox owner can add authorized
///         callers, so it controls every locked USD3 - the backing for all Base USD3.
///
///           Step 1 (Safe): timelock.scheduleBatch(...)
///           Step 2 (Safe, >= 7d after step 1): timelock.executeBatch(...)
///           The timelock runs: lockBox.acceptOwnership()
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script script/gnosis-txs/Usd3EthereumTimelock7d.s.sol --rpc-url $ETHEREUM_MAINNET_RPC_URL
contract Usd3EthereumTimelock7d is Usd3TimelockOp {
    function run() external {
        require(block.chainid == ETHEREUM, "Ethereum only");
        s_hc = new HelperConfig();
        address pool = s_hc.getDeployedTokenPool(ETHEREUM);
        address lockBox = s_hc.getDeployedLockBox(ETHEREUM);
        _requireCode(lockBox, "Ethereum lockbox");

        require(ILockBox(lockBox).getToken() == USD3, "lockbox is not bound to USD3");
        address[] memory callers = ILockBox(lockBox).getAllAuthorizedCallers();
        require(callers.length == 1 && callers[0] == pool, "lockbox authorized callers are not exactly [pool]");
        require(_pendingOwner(lockBox) == TIMELOCK_7D, "lockbox pending owner is not the 7d timelock");

        Op memory op = _op("USD3-ethereum-7d", TIMELOCK_7D, DELAY_7D, 1);
        op.targets[0] = lockBox;
        op.payloads[0] = abi.encodeCall(IOwnable.acceptOwnership, ());
        _writeAndSimulate(op);

        require(IOwnable(lockBox).owner() == TIMELOCK_7D, "SIM FAILED: lockbox owner is not the 7d timelock");
        callers = ILockBox(lockBox).getAllAuthorizedCallers();
        require(callers.length == 1 && callers[0] == pool, "SIM FAILED: lockbox authorized callers changed");
        console.log("[OK] 7d timelock owns the lockbox; the pool is still its only caller");
    }
}
