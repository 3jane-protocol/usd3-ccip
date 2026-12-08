// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {ICrossChainToken, Usd3TimelockOp} from "./Usd3TimelockOp.sol";

/// @title Usd3BaseTimelock7d
/// @notice Base, 7d timelock: accepts the Base USD3 DEFAULT_ADMIN_ROLE, completing the token handoff. The deployer
///         loses the role on accept; it must already have revoked its own mint, burn and BURN_MINT_ADMIN roles.
///
///           Step 1 (Safe): timelock.scheduleBatch(...)
///           Step 2 (Safe, >= 7d after step 1): timelock.executeBatch(...)
///           The timelock runs: token.acceptDefaultAdminTransfer()
///
/// Usage (no broadcast - writes ./output/*.json and simulates):
///   forge script script/gnosis-txs/Usd3BaseTimelock7d.s.sol --rpc-url $ETHEREUM_MAINNET_BASE_1_RPC_URL
contract Usd3BaseTimelock7d is Usd3TimelockOp {
    bytes32 internal constant DEFAULT_ADMIN_ROLE = 0x00;

    function run() external {
        require(block.chainid == BASE, "Base only");
        s_hc = new HelperConfig();
        ICrossChainToken token = ICrossChainToken(s_hc.getDeployedToken(BASE));
        address pool = s_hc.getDeployedTokenPool(BASE);
        _requireCode(address(token), "Base token");
        address deployer = token.defaultAdmin();

        (address pending,) = token.pendingDefaultAdmin();
        require(pending == TIMELOCK_7D, "token pending default admin is not the 7d timelock");
        require(token.hasRole(keccak256("BURN_MINT_ADMIN_ROLE"), TIMELOCK_7D), "7d timelock lacks BURN_MINT_ADMIN_ROLE");
        require(
            token.hasRole(keccak256("MINTER_ROLE"), pool) && token.hasRole(keccak256("BURNER_ROLE"), pool),
            "pool lacks MINTER_ROLE or BURNER_ROLE"
        );
        require(
            !token.hasRole(keccak256("MINTER_ROLE"), deployer) && !token.hasRole(keccak256("BURNER_ROLE"), deployer)
                && !token.hasRole(keccak256("BURN_MINT_ADMIN_ROLE"), deployer),
            "deployer still holds mint, burn or BURN_MINT_ADMIN - revoke them before handing off"
        );

        Op memory op = _op("USD3-base-7d", TIMELOCK_7D, DELAY_7D, 1);
        op.targets[0] = address(token);
        op.payloads[0] = abi.encodeCall(ICrossChainToken.acceptDefaultAdminTransfer, ());
        _writeAndSimulate(op);

        require(token.defaultAdmin() == TIMELOCK_7D, "SIM FAILED: default admin is not the 7d timelock");
        require(!token.hasRole(DEFAULT_ADMIN_ROLE, deployer), "SIM FAILED: deployer still holds DEFAULT_ADMIN_ROLE");
        console.log("[OK] 7d timelock is the Base USD3 default admin; the deployer holds no token role");
    }
}
