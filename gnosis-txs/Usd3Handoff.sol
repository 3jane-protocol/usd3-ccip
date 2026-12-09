// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {HelperConfig} from "../script/HelperConfig.s.sol";
import {GnosisHelpers} from "../script/utils/GnosisHelpers.sol";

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
    function isOperation(bytes32 id) external view returns (bool);
    function isOperationPending(bytes32 id) external view returns (bool);
    function isOperationReady(bytes32 id) external view returns (bool);
    function isOperationDone(bytes32 id) external view returns (bool);
}

interface IOwnable {
    function owner() external view returns (address);
    function acceptOwnership() external;
}

interface ITokenAdminRegistry {
    struct TokenConfig {
        address administrator;
        address pendingAdministrator;
        address tokenPool;
    }

    function owner() external view returns (address);
    function getTokenConfig(address token) external view returns (TokenConfig memory);
    function proposeAdministrator(address localToken, address administrator) external;
    function acceptAdminRole(address localToken) external;
    function setPool(address localToken, address pool) external;
}

interface IPool {
    function getToken() external view returns (address);
    function isSupportedChain(uint64 remoteChainSelector) external view returns (bool);
    function getRemoteToken(uint64 remoteChainSelector) external view returns (bytes memory);
    function getRemotePools(uint64 remoteChainSelector) external view returns (bytes[] memory);
    function getDynamicConfig() external view returns (address router, address rateLimitAdmin, address feeAdmin);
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
    function defaultAdmin() external view returns (address);
    function pendingDefaultAdmin() external view returns (address newAdmin, uint48 schedule);
    function acceptDefaultAdminTransfer() external;
    function hasRole(bytes32 role, address account) external view returns (bool);
}

/// @notice Shared plumbing for the USD3 handoff on one chain: the 24h and 7d timelock operations are scheduled in one
///         Safe transaction and executed in two (each when its delay has passed), and the whole lifecycle is simulated
///         on a fork as the Safe before any bundle is signed.
///
///           output/<name>-<chainId>-step1-schedule.json     Safe: schedule every operation
///           output/<name>-<chainId>-step2-execute-24h.json  Safe: execute the 24h operation   (>= 24h after step 1)
///           output/<name>-<chainId>-step3-execute-7d.json   Safe: execute the 7d operation, then any late one
///                                                                                              (>= 7d after step 1)
abstract contract Usd3Handoff is GnosisHelpers {
    address internal constant USD3 = 0x056B269Eb1f75477a8666ae8C7fE01b64dD55eCc;
    address internal constant SAFE = 0x33333333Bd7045F1A601A1E289D7AB21036fB5EF;
    address internal constant TIMELOCK_24H = 0x1dCcD4628d48a50C1A7adEA3848bcC869f08f8C2;
    address internal constant TIMELOCK_7D = 0x3D3C41419Ab401cd25055E8f9421D7D96d887885;
    uint256 internal constant DELAY_24H = 1 days;
    uint256 internal constant DELAY_7D = 7 days;
    uint256 internal constant ETHEREUM = 1;
    uint256 internal constant BASE = 8453;

    struct Op {
        string name;
        address timelock;
        uint256 delay;
        address[] targets;
        bytes[] payloads;
    }

    HelperConfig internal s_hc;

    function _op(string memory name, address timelock, uint256 delay, uint256 n) internal pure returns (Op memory op) {
        op.name = name;
        op.timelock = timelock;
        op.delay = delay;
        op.targets = new address[](n);
        op.payloads = new bytes[](n);
    }

    /// @dev Non-zero so the same payload can be scheduled again after a cancel or a redeploy: an id stays
    ///      `isOperation` forever once scheduled. Both bundles derive the id from it, so they cannot drift.
    function _salt(Op memory op) internal pure returns (bytes32) {
        return keccak256(bytes(string.concat("USD3 CCIP handoff: ", op.name, " v1")));
    }

    function _id(Op memory op) internal pure returns (bytes32) {
        return ITimelock(op.timelock)
            .hashOperationBatch(op.targets, new uint256[](op.targets.length), op.payloads, bytes32(0), _salt(op));
    }

    /// @dev The operations of one chain's handoff. `late` is optional (empty targets = none): an operation on the 24h
    ///      timelock scheduled with the 7d delay and executed in step 3 right after the 7d operation, for calls that
    ///      must not take effect until the 7d powers have been handed off.
    struct Plan {
        Op op24;
        Op op7;
        Op late;
    }

    /// @notice Checks the timelocks, writes the three bundles, then simulates schedule -> 24h -> execute 24h -> 7d ->
    ///         execute 7d (+ late) as the Safe.
    function _writeAndSimulate(string memory name, Plan memory plan) internal {
        bool hasLate = plan.late.targets.length != 0;
        _checkTimelock(plan.op24);
        _checkTimelock(plan.op7);
        if (hasLate) _checkTimelock(plan.late);
        string memory prefix = string.concat(name, "-", vm.toString(block.chainid));
        string memory header = _getGnosisHeader(vm.toString(block.chainid), vm.toString(SAFE));

        string memory schedule = string.concat(header, _scheduleTx(plan.op24, false));
        if (hasLate) schedule = string.concat(schedule, _scheduleTx(plan.late, false));
        schedule = _writeBundle(
            string.concat(prefix, "-step1-schedule"), string.concat(schedule, _scheduleTx(plan.op7, true))
        );
        string memory exec24 = _writeBundle(
            string.concat(prefix, "-step2-execute-24h"), string.concat(header, _executeTx(plan.op24, true))
        );
        string memory step3 = string.concat(header, _executeTx(plan.op7, !hasLate));
        if (hasLate) step3 = string.concat(step3, _executeTx(plan.late, true));
        step3 = _writeBundle(string.concat(prefix, "-step3-execute-7d"), step3);
        console.log("Wrote", schedule);
        console.log("Wrote", exec24);
        console.log("Wrote", step3);
        _simulate(schedule, exec24, step3, plan, hasLate);
    }

    function _simulate(
        string memory schedule,
        string memory exec24,
        string memory step3,
        Plan memory plan,
        bool hasLate
    ) internal {
        // forge-lint: disable-next-line(environment-read-across-mutation) - t0 is meant to be the pre-warp schedule time
        uint256 t0 = block.timestamp;
        console.log("=== Simulating step 1 (schedule) ===");
        _executeGnosisTransactionBundle(schedule);
        require(_pending(plan.op24) && _pending(plan.op7), "SIM FAILED: not pending after schedule");
        require(!hasLate || _pending(plan.late), "SIM FAILED: late operation not pending after schedule");
        require(!_ready(plan.op24) && !_ready(plan.op7), "SIM FAILED: ready before the delay");

        vm.warp(t0 + DELAY_24H + 1);
        require(_ready(plan.op24) && !_ready(plan.op7), "SIM FAILED: wrong readiness after 24h");
        require(!hasLate || !_ready(plan.late), "SIM FAILED: late operation ready after 24h");
        console.log("=== Simulating step 2 (execute 24h) ===");
        _executeGnosisTransactionBundle(exec24);
        require(_done(plan.op24), "SIM FAILED: 24h operation not done");
        _afterStep2Simulation();

        vm.warp(t0 + DELAY_7D + 1);
        require(_ready(plan.op7), "SIM FAILED: 7d operation not ready after 7d");
        console.log("=== Simulating step 3 (execute 7d) ===");
        _executeGnosisTransactionBundle(step3);
        require(_done(plan.op7) && (!hasLate || _done(plan.late)), "SIM FAILED: step 3 operations not done");
    }

    /// @dev Hook for chain-specific checks of the state between step 2 and step 3.
    function _afterStep2Simulation() internal virtual {}

    function _pending(Op memory op) internal view returns (bool) {
        return ITimelock(op.timelock).isOperationPending(_id(op));
    }

    function _ready(Op memory op) internal view returns (bool) {
        return ITimelock(op.timelock).isOperationReady(_id(op));
    }

    function _done(Op memory op) internal view returns (bool) {
        return ITimelock(op.timelock).isOperationDone(_id(op));
    }

    function _scheduleTx(Op memory op, bool isLast) internal pure returns (string memory) {
        return _getGnosisTransaction(vm.toString(op.timelock), vm.toString(_scheduleData(op)), "0", isLast);
    }

    function _executeTx(Op memory op, bool isLast) internal pure returns (string memory) {
        return _getGnosisTransaction(
            vm.toString(op.timelock),
            vm.toString(_timelockExecuteBatchData(op.targets, op.payloads, bytes32(0), _salt(op))),
            "0",
            isLast
        );
    }

    /// @dev The timelock's own minimum delay must be the one expected for it; an operation may use a longer delay.
    function _checkTimelock(Op memory op) internal view {
        ITimelock tl = ITimelock(op.timelock);
        uint256 expected = op.timelock == TIMELOCK_24H ? DELAY_24H : DELAY_7D;
        require(tl.getMinDelay() == expected, "timelock minDelay differs from the expected delay");
        require(op.delay >= expected, "operation delay below the timelock minimum");
        require(tl.hasRole(tl.PROPOSER_ROLE(), SAFE), "Safe is not a timelock proposer");
        require(tl.hasRole(tl.EXECUTOR_ROLE(), SAFE), "Safe is not a timelock executor");
        require(!tl.isOperation(_id(op)), "operation already scheduled");
        console.log(string.concat(op.name, " operation id: ", vm.toString(_id(op))));
    }

    function _scheduleData(Op memory op) internal pure returns (bytes memory) {
        return _timelockScheduleBatchData(op.targets, op.payloads, bytes32(0), _salt(op), op.delay);
    }

    /// @dev Chainlink Ownable2Step has no pendingOwner getter: one of slots 0/1 is the owner, the other the
    ///      pending owner (the same self-checked read the repo's roles auditor uses).
    function _pendingOwner(address target) internal view returns (address) {
        address owner = IOwnable(target).owner();
        address s0 = address(uint160(uint256(vm.load(target, bytes32(uint256(0))))));
        address s1 = address(uint160(uint256(vm.load(target, bytes32(uint256(1))))));
        if (s0 == owner) return s1;
        if (s1 == owner) return s0;
        revert("could not read the pending owner from storage");
    }

    /// @dev The lane must name exactly the other chain's recorded pool and token: a lane to any other pool (e.g. one
    ///      from an abandoned deployment) would pass a plain isSupportedChain check.
    function _requireLane(address pool, uint64 remoteSelector, address remotePool, address remoteToken) internal view {
        require(IPool(pool).isSupportedChain(remoteSelector), "lane to the remote chain not applied");
        require(
            keccak256(IPool(pool).getRemoteToken(remoteSelector)) == keccak256(abi.encode(remoteToken)),
            "lane remote token differs from the remote project store"
        );
        bytes[] memory pools = IPool(pool).getRemotePools(remoteSelector);
        require(
            pools.length == 1 && keccak256(pools[0]) == keccak256(abi.encode(remotePool)),
            "lane remote pools are not exactly the remote project store pool"
        );
    }

    function _requireCode(address a, string memory what) internal view {
        require(a.code.length != 0, string.concat(what, " has no code - not deployed or not in the project store"));
    }
}
