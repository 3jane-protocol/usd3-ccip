// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {TokenPool} from "@chainlink/contracts-ccip/contracts/pools/TokenPool.sol";
import {RateLimiter} from "@chainlink/contracts-ccip/contracts/libraries/RateLimiter.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {IPool, Usd3TimelockOp} from "./Usd3TimelockOp.sol";

/// @title Usd3BridgeRateLimits
/// @notice Emergency bridge stop for the USD3 lane on the current chain: two direct Safe bundles (no timelock), as the
///         pool's rateLimitAdmin. Pause throttles both directions to capacity 1, rate 1 (one base unit; an enabled
///         limiter, never a disabled one, which would mean unlimited). Resume restores the limits declared in the
///         project store's lanes{}. USD3 itself keeps transferring; only bridging stops.
///
///           output/USD3-bridge-pause-<chainId>.json   Safe -> pool.setRateLimitConfig(throttle)
///           output/USD3-bridge-resume-<chainId>.json  Safe -> pool.setRateLimitConfig(declared limits)
///
/// @dev In-flight messages fail at a paused destination and can be manually executed after resume. Pause both chains
///      to stop the lane in both directions.
///
/// Usage (no broadcast - writes ./output/*.json and simulates pause -> resume):
///   forge script script/gnosis-txs/Usd3BridgeRateLimits.s.sol --rpc-url <chain RPC>
contract Usd3BridgeRateLimits is Usd3TimelockOp {
    using stdJson for string;

    function run() external {
        require(block.chainid == ETHEREUM || block.chainid == BASE, "Ethereum or Base only");
        s_hc = new HelperConfig();
        uint256 remoteChainId = block.chainid == ETHEREUM ? BASE : ETHEREUM;
        address pool = s_hc.getDeployedTokenPool(block.chainid);
        uint64 remote = s_hc.getNetworkConfig(remoteChainId).chainSelector;
        _requireCode(pool, "local pool");
        _requireLane(pool, remote, s_hc.getDeployedTokenPool(remoteChainId), s_hc.getDeployedToken(remoteChainId));
        (, address rateLimitAdmin,) = IPool(pool).getDynamicConfig();
        require(rateLimitAdmin == SAFE, "the Safe is not the pool's rateLimitAdmin");

        (RateLimiter.Config memory out, RateLimiter.Config memory inb) =
            _declared(s_hc.getSelectorName(block.chainid), s_hc.getSelectorName(remoteChainId));
        RateLimiter.Config memory throttle = RateLimiter.Config({isEnabled: true, capacity: 1, rate: 1});

        string memory id = vm.toString(block.chainid);
        string memory pausePath =
            _writeBundle(string.concat("USD3-bridge-pause-", id), _bundle(pool, remote, throttle, throttle));
        string memory resumePath =
            _writeBundle(string.concat("USD3-bridge-resume-", id), _bundle(pool, remote, out, inb));
        console.log("Wrote", pausePath);
        console.log("Wrote", resumePath);

        console.log("=== Simulating pause ===");
        _executeGnosisTransactionBundle(pausePath);
        _requireConfig(pool, remote, throttle, throttle, "SIM FAILED: lane not throttled after pause");
        console.log("=== Simulating resume ===");
        _executeGnosisTransactionBundle(resumePath);
        _requireConfig(pool, remote, out, inb, "SIM FAILED: declared limits not restored after resume");
        console.log("[OK] pause throttles both directions to 1/1; resume restores the declared limits");
    }

    function _bundle(address pool, uint64 remote, RateLimiter.Config memory out, RateLimiter.Config memory inb)
        internal
        view
        returns (string memory)
    {
        TokenPool.RateLimitConfigArgs[] memory args = new TokenPool.RateLimitConfigArgs[](1);
        args[0] = TokenPool.RateLimitConfigArgs({
            remoteChainSelector: remote,
            fastFinality: false,
            outboundRateLimiterConfig: out,
            inboundRateLimiterConfig: inb
        });
        return _singleTxBundle(SAFE, pool, abi.encodeCall(TokenPool.setRateLimitConfig, (args)));
    }

    /// @dev The lane declared in project/<local>.json under lanes.<remote>: outbound capacity/rate and inbound{}.
    function _declared(string memory local, string memory remote)
        internal
        view
        returns (RateLimiter.Config memory out, RateLimiter.Config memory inb)
    {
        string memory json = vm.readFile(string.concat(vm.projectRoot(), "/project/", local, ".json"));
        string memory lane = string.concat(".lanes.", remote);
        out = RateLimiter.Config({
            isEnabled: true,
            capacity: uint128(vm.parseUint(json.readString(string.concat(lane, ".capacity")))),
            rate: uint128(vm.parseUint(json.readString(string.concat(lane, ".rate"))))
        });
        inb = RateLimiter.Config({
            isEnabled: true,
            capacity: uint128(vm.parseUint(json.readString(string.concat(lane, ".inbound.capacity")))),
            rate: uint128(vm.parseUint(json.readString(string.concat(lane, ".inbound.rate"))))
        });
    }

    function _requireConfig(
        address pool,
        uint64 remote,
        RateLimiter.Config memory out,
        RateLimiter.Config memory inb,
        string memory err
    ) internal view {
        (RateLimiter.TokenBucket memory o, RateLimiter.TokenBucket memory i) =
            TokenPool(pool).getCurrentRateLimiterState(remote, false);
        require(
            o.isEnabled && i.isEnabled && o.capacity == out.capacity && o.rate == out.rate && i.capacity == inb.capacity
                && i.rate == inb.rate,
            err
        );
    }
}
