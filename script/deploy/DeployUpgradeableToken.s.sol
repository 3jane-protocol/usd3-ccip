// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {ERC1967Utils} from "@openzeppelin/contracts@5.3.0/proxy/ERC1967/ERC1967Utils.sol";
import {Script, console} from "forge-std/Script.sol";
import {HelperUtils} from "../utils/HelperUtils.s.sol";
import {HelperConfig} from "../HelperConfig.s.sol";
import {DeploymentRecorder} from "../utils/DeploymentRecorder.s.sol";
import {RegistryWriter} from "../../src/utils/RegistryWriter.sol";
import {OutcomeLog} from "../../src/base/OutcomeLog.sol";
import {
    BurnMintERC20PausableTransparent
} from "@chainlink/contracts/src/v0.8/shared/token/ERC20/upgradeable/BurnMintERC20PausableTransparent.sol";
import {
    BurnMintERC20Transparent
} from "@chainlink/contracts/src/v0.8/shared/token/ERC20/upgradeable/BurnMintERC20Transparent.sol";
import {
    TransparentUpgradeableProxy
} from "@openzeppelin/contracts@5.3.0/proxy/transparent/TransparentUpgradeableProxy.sol";

interface ICreateX {
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address);
    function computeCreate3Address(bytes32 salt, address deployer) external view returns (address);
}

/// @notice Deploys Chainlink's upgradeable, pausable BurnMint token behind an OpenZeppelin transparent proxy, with
///         the proxy placed by CreateX CREATE3 so the token address depends only on the deployer and
///         CREATE3_SALT_TAG: the same pair gives the same address on every chain. Records the proxy as the token.
/// @dev The proxy's ProxyAdmin is owned by PROXY_ADMIN_OWNER from construction, so upgrade authority never passes
///      through the deployer. The deployer is the initial DEFAULT_ADMIN and ccipAdmin (register, then hand off) and
///      gets no mint or burn role: the pool deploy grants those to the pool. PAUSER_ROLE is left unassigned.
///
/// Env: TOKEN_NAME TOKEN_SYMBOL TOKEN_DECIMALS TOKEN_MAX_SUPPLY TOKEN_PRE_MINT (script/input/token.json fallback),
///      CREATE3_SALT_TAG (required, up to 11 bytes), PROXY_ADMIN_OWNER (required).
contract DeployUpgradeableToken is Script {
    ICreateX internal constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);

    struct TokenConfig {
        string name;
        string symbol;
        uint8 decimals;
        uint256 maxSupply;
        uint256 preMint;
    }

    function run() external {
        HelperConfig helperConfig = new HelperConfig();
        string memory selectorName = helperConfig.getSelectorName(block.chainid);
        TokenConfig memory cfg = _loadTokenConfig(string.concat(vm.projectRoot(), "/script/input/token.json"));
        address proxyAdminOwner = vm.envAddress("PROXY_ADMIN_OWNER");
        require(proxyAdminOwner != address(0), "PROXY_ADMIN_OWNER must be set");
        require(address(CREATEX).code.length != 0, "CreateX is not deployed on this chain");

        RegistryWriter._guard(selectorName, DeploymentRecorder._tokenName(cfg.symbol));

        vm.startBroadcast();
        // forge-lint: disable-next-line(unused-return) - the discarded CallerMode is necessarily a broadcast mode
        (, address deployer,) = vm.readCallers();
        address token = _deployProxy(cfg, deployer, proxyAdminOwner);
        OutcomeLog._sending(string.concat("deploy ", cfg.symbol, " behind a CREATE3 transparent proxy"));
        vm.stopBroadcast();

        _verify(token, cfg, deployer, proxyAdminOwner);
        DeploymentRecorder._recordToken(
            vm, selectorName, helperConfig.getNetworkConfig(block.chainid).chainNameIdentifier, cfg.symbol, token
        );
    }

    /// @dev Sender-protected salt with no chain ID: only `deployer` can use it, and it maps to one address everywhere.
    function _deployProxy(TokenConfig memory cfg, address deployer, address proxyAdminOwner)
        internal
        returns (address token)
    {
        string memory tag = vm.envString("CREATE3_SALT_TAG");
        require(bytes(tag).length != 0 && bytes(tag).length <= 11, "CREATE3_SALT_TAG must be 1-11 bytes");
        bytes32 salt = bytes32(abi.encodePacked(deployer, bytes1(0x00), bytes11(bytes(tag))));
        address predicted = CREATEX.computeCreate3Address(keccak256(abi.encode(deployer, salt)), address(CREATEX));
        console.log(string.concat("CREATE3 salt:      ", vm.toString(salt)));
        console.log(string.concat("Token (proxy) at:  ", vm.toString(predicted)));
        require(predicted.code.length == 0, "CREATE3 address already has code");

        address implementation = address(new BurnMintERC20PausableTransparent());
        console.log(string.concat("Implementation:    ", vm.toString(implementation)));
        bytes memory init = abi.encodeCall(
            BurnMintERC20Transparent.initialize,
            (cfg.name, cfg.symbol, cfg.decimals, cfg.maxSupply, cfg.preMint, deployer)
        );
        token = CREATEX.deployCreate3(
            salt,
            abi.encodePacked(
                type(TransparentUpgradeableProxy).creationCode, abi.encode(implementation, proxyAdminOwner, init)
            )
        );
        require(token == predicted, "CREATE3 deployed at an unexpected address");
    }

    function _verify(address token, TokenConfig memory cfg, address deployer, address proxyAdminOwner) internal view {
        BurnMintERC20PausableTransparent t = BurnMintERC20PausableTransparent(token);
        require(t.defaultAdmin() == deployer && t.getCCIPAdmin() == deployer, "unexpected initial admin");
        require(t.decimals() == cfg.decimals, "decimals mismatch");
        address proxyAdmin = address(uint160(uint256(vm.load(token, ERC1967Utils.ADMIN_SLOT))));
        (bool ok, bytes memory owner) = proxyAdmin.staticcall(abi.encodeWithSignature("owner()"));
        require(ok && abi.decode(owner, (address)) == proxyAdminOwner, "ProxyAdmin owner is not PROXY_ADMIN_OWNER");
        console.log(string.concat("ProxyAdmin:        ", vm.toString(proxyAdmin)));
    }

    function _loadTokenConfig(string memory path) internal view returns (TokenConfig memory cfg) {
        cfg.name = vm.envOr("TOKEN_NAME", HelperUtils._getStringFromJson(vm, path, ".name"));
        cfg.symbol = vm.envOr("TOKEN_SYMBOL", HelperUtils._getStringFromJson(vm, path, ".symbol"));
        cfg.decimals = uint8(vm.envOr("TOKEN_DECIMALS", HelperUtils._getUintFromJson(vm, path, ".decimals")));
        cfg.maxSupply = vm.envOr("TOKEN_MAX_SUPPLY", HelperUtils._getUintFromJson(vm, path, ".maxSupply"));
        cfg.preMint = vm.envOr("TOKEN_PRE_MINT", HelperUtils._getUintFromJson(vm, path, ".preMint"));
        console.log(string.concat("Token: ", cfg.name, " (", cfg.symbol, "), decimals ", vm.toString(cfg.decimals)));
    }
}
