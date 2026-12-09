// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script} from "forge-std/Script.sol";

interface ITimelockBatch {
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

/// @notice Writes Safe Transaction Builder bundles and simulates them on the current fork as the Safe.
/// @dev Ported from ether.fi cash-v3 `scripts/utils/GnosisHelpers.sol`. A per-proposal script builds its calls,
///      writes them with `_writeBundle` to `output/`, then replays them with `_executeGnosisTransactionBundle`.
abstract contract GnosisHelpers is Script {
    /// @notice Runs every transaction in a bundle as its Safe, reverting on the first failure.
    function _executeGnosisTransactionBundle(string memory transactionPath) internal {
        string memory json = vm.readFile(transactionPath);
        address safe = vm.parseJsonAddress(json, ".safeAddress");
        for (uint256 i = 0; vm.keyExistsJson(json, string.concat(".transactions[", vm.toString(i), "]")); i++) {
            string memory key = string.concat(".transactions[", vm.toString(i), "]");
            address to = vm.parseJsonAddress(json, string.concat(key, ".to"));
            uint256 value = vm.parseJsonUint(json, string.concat(key, ".value"));
            bytes memory data = vm.parseJsonBytes(json, string.concat(key, ".data"));
            vm.prank(safe);
            (bool success,) = to.call{value: value}(data);
            require(success, string.concat("bundle transaction ", vm.toString(i), " failed"));
        }
    }

    function _getGnosisHeader(string memory chainId, string memory safeAddress) internal pure returns (string memory) {
        return string.concat(
            "{\"chainId\":\"",
            chainId,
            "\",\"safeAddress\":\"",
            safeAddress,
            "\",\"meta\": { \"txBuilderVersion\": \"1.16.5\" }, \"transactions\": ["
        );
    }

    function _getGnosisTransaction(string memory to, string memory data, string memory value, bool isLast)
        internal
        pure
        returns (string memory)
    {
        return string.concat(
            "{\"to\":\"", to, "\",\"value\":\"", value, "\",\"data\":\"", data, "\"}", isLast ? "]}" : ","
        );
    }

    /// @notice A one-transaction bundle: the Safe calls `target` with `data`.
    function _singleTxBundle(address safe, address target, bytes memory data) internal view returns (string memory) {
        return string.concat(
            _getGnosisHeader(vm.toString(block.chainid), vm.toString(safe)),
            _getGnosisTransaction(vm.toString(target), vm.toString(data), "0", true)
        );
    }

    function _timelockScheduleBatchData(
        address[] memory targets,
        bytes[] memory payloads,
        bytes32 predecessor,
        bytes32 salt,
        uint256 delay
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(
            ITimelockBatch.scheduleBatch, (targets, new uint256[](targets.length), payloads, predecessor, salt, delay)
        );
    }

    function _timelockExecuteBatchData(
        address[] memory targets,
        bytes[] memory payloads,
        bytes32 predecessor,
        bytes32 salt
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(
            ITimelockBatch.executeBatch, (targets, new uint256[](targets.length), payloads, predecessor, salt)
        );
    }

    /// @notice Writes `output/<name>.json` and returns its path.
    function _writeBundle(string memory name, string memory json) internal returns (string memory path) {
        vm.createDir("./output", true);
        path = string.concat("./output/", name, ".json");
        vm.writeFile(path, json);
    }
}
