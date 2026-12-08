// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {CctActions} from "../../src/actions/CctActions.sol";
import {SafeBatchEmitter} from "../../src/base/SafeBatchEmitter.sol";

interface ITimelock {
    function getMinDelay() external view returns (uint256);
    function hasRole(bytes32 role, address account) external view returns (bool);
    function PROPOSER_ROLE() external view returns (bytes32);
    function EXECUTOR_ROLE() external view returns (bytes32);
    function hashOperationBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        bytes32 predecessor,
        bytes32 salt
    ) external pure returns (bytes32);
    function getTimestamp(bytes32 id) external view returns (uint256);
    function scheduleBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        bytes32 predecessor,
        bytes32 salt,
        uint256 delay
    ) external;
    function executeBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        bytes32 predecessor,
        bytes32 salt
    ) external payable;
}

interface IOwnable2Step {
    function owner() external view returns (address);
    function acceptOwnership() external;
}

interface ITokenAdminRegistry {
    struct TokenConfig {
        address administrator;
        address pendingAdministrator;
        address tokenPool;
    }

    function getTokenConfig(address token) external view returns (TokenConfig memory);
    function acceptAdminRole(address localToken) external;
    function setPool(address localToken, address pool) external;
}

interface IPool {
    function getToken() external view returns (address);
    function isSupportedChain(uint64 remoteChainSelector) external view returns (bool);
}

interface ILockReleasePool {
    function getLockBox() external view returns (address);
}

interface ILockBox {
    function getToken() external view returns (address);
    function getAllAuthorizedCallers() external view returns (address[] memory);
}

interface ICrossChainToken {
    function getCCIPAdmin() external view returns (address);
    function hasRole(bytes32 role, address account) external view returns (bool);
    function BURN_MINT_ADMIN_ROLE() external view returns (bytes32);
    function MINTER_ROLE() external view returns (bytes32);
    function BURNER_ROLE() external view returns (bytes32);
    function pendingDefaultAdmin() external view returns (address newAdmin, uint48 schedule);
    function acceptDefaultAdminTransfer() external;
}

/// @notice Builds the four governance operations that finish the USD3 Ethereum-Base handoff. Each is a pair of
///         Safe Transaction Builder batches: the Safe calls `scheduleBatch` on the timelock, waits its delay, then
///         calls `executeBatch`. Emits only; nothing is sent. Addresses resolve from the project store.
///
///   ethereum24h  24h timelock: accept pool ownership, accept the TAR admin role for USD3, setPool(USD3, pool)
///   ethereum7d   7d timelock:  accept lockbox ownership
///   base24h      24h timelock: accept pool ownership, accept the TAR admin role for the Base token
///   base7d       7d timelock:  accept the Base token's DEFAULT_ADMIN_ROLE
///
/// Usage (read-only):
///   forge script script/usd3/BuildUsd3TimelockOps.s.sol --sig "ethereum24h()" --rpc-url $ETHEREUM_MAINNET_RPC_URL
/// A batch is safe to sign once its preflight is ALL OK. Change SALT (bytes32) to re-propose after a cancel.
contract BuildUsd3TimelockOps is Script {
    address internal constant USD3 = 0x056B269Eb1f75477a8666ae8C7fE01b64dD55eCc;
    address internal constant TIMELOCK_24H = 0x1dCcD4628d48a50C1A7adEA3848bcC869f08f8C2;
    address internal constant TIMELOCK_7D = 0x3D3C41419Ab401cd25055E8f9421D7D96d887885;
    address internal constant SAFE = 0x33333333Bd7045F1A601A1E289D7AB21036fB5EF;
    uint256 internal constant ETHEREUM = 1;
    uint256 internal constant BASE = 8453;

    struct Op {
        string name;
        address timelock;
        address[] targets;
        bytes[] payloads;
    }

    bool internal s_ok;

    function ethereum24h() external {
        require(block.chainid == ETHEREUM, "Ethereum only");
        HelperConfig hc = new HelperConfig();
        address pool = hc.getDeployedTokenPool(ETHEREUM);
        address lockBox = hc.getDeployedLockBox(ETHEREUM);
        address tar = hc.getNetworkConfig(ETHEREUM).tokenAdminRegistry;
        uint64 base = hc.getNetworkConfig(BASE).chainSelector;
        _requireDeployed(pool, "Ethereum pool");
        _requireDeployed(lockBox, "Ethereum lockBox");

        _check(hc.getDeployedToken(ETHEREUM) == USD3, "store token == USD3");
        _check(IPool(pool).getToken() == USD3, "pool.getToken() == USD3");
        _check(ILockReleasePool(pool).getLockBox() == lockBox, "pool.getLockBox() == store lockBox");
        _check(IPool(pool).isSupportedChain(base), "pool lane to Base applied");
        _check(_pendingOwner(pool) == TIMELOCK_24H, "pool pending owner == 24h timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = ITokenAdminRegistry(tar).getTokenConfig(USD3);
        _check(
            cfg.pendingAdministrator == TIMELOCK_24H, "TAR pendingAdministrator == 24h (Chainlink proposeAdministrator)"
        );
        _check(cfg.administrator == address(0), "TAR administrator unset");

        Op memory op = _op("usd3-ethereum-24h", TIMELOCK_24H, 3);
        _set(op, 0, pool, abi.encodeCall(IOwnable2Step.acceptOwnership, ()));
        _set(op, 1, tar, abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (USD3)));
        _set(op, 2, tar, abi.encodeCall(ITokenAdminRegistry.setPool, (USD3, pool)));
        _emit(op);
    }

    function ethereum7d() external {
        require(block.chainid == ETHEREUM, "Ethereum only");
        HelperConfig hc = new HelperConfig();
        address pool = hc.getDeployedTokenPool(ETHEREUM);
        address lockBox = hc.getDeployedLockBox(ETHEREUM);
        _requireDeployed(lockBox, "Ethereum lockBox");

        _check(ILockBox(lockBox).getToken() == USD3, "lockBox.getToken() == USD3");
        address[] memory callers = ILockBox(lockBox).getAllAuthorizedCallers();
        _check(callers.length == 1 && callers[0] == pool, "lockBox authorized callers == [pool]");
        _check(_pendingOwner(lockBox) == TIMELOCK_7D, "lockBox pending owner == 7d timelock");

        Op memory op = _op("usd3-ethereum-7d", TIMELOCK_7D, 1);
        _set(op, 0, lockBox, abi.encodeCall(IOwnable2Step.acceptOwnership, ()));
        _emit(op);
    }

    function base24h() external {
        require(block.chainid == BASE, "Base only");
        HelperConfig hc = new HelperConfig();
        address token = hc.getDeployedToken(BASE);
        address pool = hc.getDeployedTokenPool(BASE);
        address tar = hc.getNetworkConfig(BASE).tokenAdminRegistry;
        uint64 ethereum = hc.getNetworkConfig(ETHEREUM).chainSelector;
        _requireDeployed(token, "Base token");
        _requireDeployed(pool, "Base pool");

        _check(IPool(pool).getToken() == token, "pool.getToken() == store token");
        _check(IPool(pool).isSupportedChain(ethereum), "pool lane to Ethereum applied");
        _check(_pendingOwner(pool) == TIMELOCK_24H, "pool pending owner == 24h timelock");
        ITokenAdminRegistry.TokenConfig memory cfg = ITokenAdminRegistry(tar).getTokenConfig(token);
        _check(cfg.tokenPool == pool, "TAR pool == store pool (set by the deployer)");
        _check(cfg.pendingAdministrator == TIMELOCK_24H, "TAR pendingAdministrator == 24h timelock");
        _check(ICrossChainToken(token).getCCIPAdmin() == TIMELOCK_24H, "token ccipAdmin == 24h timelock");

        Op memory op = _op("usd3-base-24h", TIMELOCK_24H, 2);
        _set(op, 0, pool, abi.encodeCall(IOwnable2Step.acceptOwnership, ()));
        _set(op, 1, tar, abi.encodeCall(ITokenAdminRegistry.acceptAdminRole, (token)));
        _emit(op);
    }

    function base7d() external {
        require(block.chainid == BASE, "Base only");
        HelperConfig hc = new HelperConfig();
        ICrossChainToken token = ICrossChainToken(hc.getDeployedToken(BASE));
        address pool = hc.getDeployedTokenPool(BASE);
        _requireDeployed(address(token), "Base token");
        _requireDeployed(pool, "Base pool");

        (address pending,) = token.pendingDefaultAdmin();
        _check(pending == TIMELOCK_7D, "token pendingDefaultAdmin == 7d timelock");
        _check(token.hasRole(token.BURN_MINT_ADMIN_ROLE(), TIMELOCK_7D), "7d timelock holds BURN_MINT_ADMIN_ROLE");
        _check(
            token.hasRole(token.MINTER_ROLE(), pool) && token.hasRole(token.BURNER_ROLE(), pool),
            "pool holds MINTER_ROLE and BURNER_ROLE"
        );

        Op memory op = _op("usd3-base-7d", TIMELOCK_7D, 1);
        _set(op, 0, address(token), abi.encodeCall(ICrossChainToken.acceptDefaultAdminTransfer, ()));
        _emit(op);
    }

    function _op(string memory name, address timelock, uint256 n) internal pure returns (Op memory op) {
        op.name = name;
        op.timelock = timelock;
        op.targets = new address[](n);
        op.payloads = new bytes[](n);
    }

    function _set(Op memory op, uint256 i, address target, bytes memory payload) internal pure {
        op.targets[i] = target;
        op.payloads[i] = payload;
    }

    function _emit(Op memory op) internal {
        ITimelock tl = ITimelock(op.timelock);
        _check(tl.hasRole(tl.PROPOSER_ROLE(), SAFE), "Safe holds PROPOSER_ROLE");
        _check(tl.hasRole(tl.EXECUTOR_ROLE(), SAFE), "Safe holds EXECUTOR_ROLE");

        uint256[] memory values = new uint256[](op.targets.length);
        bytes32 salt = vm.envOr("SALT", keccak256(bytes(string.concat(op.name, " v1"))));
        uint256 delay = tl.getMinDelay();
        _writeBatch(
            op,
            "-schedule",
            "timelock scheduleBatch",
            abi.encodeCall(ITimelock.scheduleBatch, (op.targets, values, op.payloads, bytes32(0), salt, delay))
        );
        _writeBatch(
            op,
            "-execute",
            "timelock executeBatch",
            abi.encodeCall(ITimelock.executeBatch, (op.targets, values, op.payloads, bytes32(0), salt))
        );
        _log(op, tl.hashOperationBatch(op.targets, values, op.payloads, bytes32(0), salt), salt, delay);
    }

    function _writeBatch(Op memory op, string memory kind, string memory description, bytes memory data) internal {
        CctActions.Call[] memory calls = new CctActions.Call[](1);
        calls[0] = CctActions.Call({target: op.timelock, value: 0, data: data});
        string memory path = string.concat("batches/", op.name, kind, ".", vm.toString(block.chainid), ".json");
        vm.createDir("batches", true);
        SafeBatchEmitter._write(path, block.chainid, SAFE, string.concat(op.name, kind), description, calls);
        console.log(string.concat("Batch written: ", path));
    }

    function _log(Op memory op, bytes32 id, bytes32 salt, uint256 delay) internal view {
        console.log(string.concat("Operation ", op.name, " on timelock ", vm.toString(op.timelock)));
        for (uint256 i = 0; i < op.targets.length; i++) {
            console.log(string.concat("  ", vm.toString(i + 1), ". ", vm.toString(op.targets[i])));
            console.log(string.concat("     ", vm.toString(op.payloads[i])));
        }
        console.log(string.concat("  id    ", vm.toString(id)));
        console.log(string.concat("  salt  ", vm.toString(salt)));
        console.log(string.concat("  delay ", vm.toString(delay)));
        uint256 ts = ITimelock(op.timelock).getTimestamp(id);
        if (ts == 1) console.log("  state DONE (already executed)");
        else if (ts > 1) console.log(string.concat("  state scheduled, ready at unix ", vm.toString(ts)));
        else console.log("  state not scheduled");
        console.log(s_ok ? "Preflight: ALL OK" : "Preflight: NOT READY (see FAIL lines) - do not sign yet");
        console.log("NOT SENT (Safe batch to sign)");
    }

    /// @dev Chainlink Ownable2Step has no pendingOwner getter: one of slots 0/1 is the owner, the other the pending
    ///      owner (the same self-checked read the repo's roles auditor uses).
    function _pendingOwner(address target) internal view returns (address) {
        address owner = IOwnable2Step(target).owner();
        address s0 = address(uint160(uint256(vm.load(target, bytes32(uint256(0))))));
        address s1 = address(uint160(uint256(vm.load(target, bytes32(uint256(1))))));
        if (s0 == owner) return s1;
        if (s1 == owner) return s0;
        return address(0);
    }

    function _requireDeployed(address a, string memory what) internal view {
        require(a.code.length != 0, string.concat(what, " not deployed or not in the project store"));
    }

    function _check(bool cond, string memory what) internal {
        if (!cond) s_ok = false;
        console.log(string.concat(cond ? "  OK   " : "  FAIL ", what));
    }

    function setUp() public {
        s_ok = true;
    }
}
