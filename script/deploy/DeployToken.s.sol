// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {HelperUtils} from "../utils/HelperUtils.s.sol"; // Utility functions for JSON parsing and chain info
import {HelperConfig} from "../HelperConfig.s.sol"; // Network configuration helper
import {DeploymentRecorder} from "../utils/DeploymentRecorder.s.sol";
import {RegistryWriter} from "../../src/utils/RegistryWriter.sol";
import {BaseERC20} from "@chainlink/contracts-ccip/contracts/tokens/BaseERC20.sol";
import {CrossChainToken} from "@chainlink/contracts-ccip/contracts/tokens/CrossChainToken.sol";
import {OutcomeLog} from "../../src/base/OutcomeLog.sol";

interface ICreateX {
    function deployCreate3(bytes32 salt, bytes memory initCode) external payable returns (address);
    function computeCreate3Address(bytes32 salt, address deployer) external view returns (address);
}

/// @notice Deploys a cross-chain ERC20 token (CrossChainToken) and records it in the address registry.
/// @dev Set CREATE3_SALT_TAG (up to 11 bytes) to deploy through CreateX's CREATE3 instead, at an address that
///      depends only on the deployer and the tag, so the same deployer and tag give the same address on every
///      chain. The salt is sender-protected (only this deployer can use it) and carries no chain ID.
contract DeployToken is Script {
    ICreateX internal constant CREATEX = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);

    HelperConfig public helperConfig;

    struct TokenConfig {
        string name;
        string symbol;
        uint8 decimals;
        uint256 maxSupply;
        uint256 preMint;
        address preMintRecipient;
        address ccipAdmin;
    }

    function run() external {
        // Initialize HelperConfig
        helperConfig = new HelperConfig();

        uint256 chainId = block.chainid;
        string memory chainName = helperConfig.getChainName(chainId);
        string memory selectorName = helperConfig.getSelectorName(chainId);

        console.log("");
        console.log("========================================");
        console.log(unicode"🪙 Deploy Token");
        console.log("========================================");
        console.log(string.concat("Chain:        ", chainName));
        console.log(string.concat("Action:       ", "Deploy token"));
        console.log("========================================");
        console.log("");

        string memory root = vm.projectRoot();
        string memory tokenConfigPath = string.concat(root, "/script/input/token.json");

        TokenConfig memory tokenConfig = _loadTokenConfig(tokenConfigPath);

        // Refuse to redeploy over a live registry entry (FORCE_REDEPLOY=true overrides). Keyed on the
        // unique deployment name so distinct symbols on one chain never collide.
        RegistryWriter._guard(selectorName, DeploymentRecorder._tokenName(tokenConfig.symbol));

        vm.startBroadcast();

        // forge-lint: disable-next-line(unused-return) - the discarded CallerMode is necessarily a broadcast mode - this sits inside an open startBroadcast
        (, address broadcaster,) = vm.readCallers();

        // Default preMintRecipient to broadcaster if a pre-mint is requested but no recipient was specified
        if (tokenConfig.preMint > 0 && tokenConfig.preMintRecipient == address(0)) {
            tokenConfig.preMintRecipient = broadcaster;
        }

        console.log(string.concat("  Pre-mint Recipient:           ", vm.toString(tokenConfig.preMintRecipient)));
        // ccipAdmin address(0) resolves to msg.sender (broadcaster) inside BaseERC20 constructor
        console.log(
            string.concat(
                "  CCIP Admin:                   ",
                tokenConfig.ccipAdmin == address(0) ? vm.toString(broadcaster) : vm.toString(tokenConfig.ccipAdmin)
            )
        );
        console.log("");

        console.log(
            string.concat("\n[Step 1] Deploying ", tokenConfig.name, " (", tokenConfig.symbol, ") on ", chainName)
        );
        BaseERC20.ConstructorParams memory params = BaseERC20.ConstructorParams({
            name: tokenConfig.name,
            symbol: tokenConfig.symbol,
            maxSupply: tokenConfig.maxSupply,
            preMint: tokenConfig.preMint,
            preMintRecipient: tokenConfig.preMintRecipient,
            decimals: tokenConfig.decimals,
            ccipAdmin: tokenConfig.ccipAdmin
        });
        CrossChainToken token = _deploy(params, broadcaster);
        address tokenAddress = address(token);
        console.log(string.concat("Token deployed at: ", vm.toString(tokenAddress)));
        console.log(helperConfig.getExplorerUrl(chainId, "/address/", tokenAddress));

        // Grant mint and burn roles to the specified address
        address rolesRecipient = vm.envOr("ROLES_RECIPIENT", broadcaster); // Default to deployer if not set
        console.log(string.concat("\n[Step 2] Granting mint and burn roles to: ", vm.toString(rolesRecipient)));
        token.grantMintAndBurnRoles(rolesRecipient);
        OutcomeLog._sending(string.concat("grant mint and burn roles to ", vm.toString(rolesRecipient)));

        vm.stopBroadcast();

        string memory chainNameIdentifier = helperConfig.getNetworkConfig(chainId).chainNameIdentifier;

        console.log("");
        console.log("========================================");
        OutcomeLog._sending(string.concat("deploy the token on ", chainName));
        console.log("========================================");
        console.log(string.concat("Token Address: ", vm.toString(tokenAddress)));
        console.log(helperConfig.getExplorerUrl(chainId, "/address/", tokenAddress));
        console.log("");
        // Single writer: one call emits the detailed ledger file AND records the address in the
        // registry (deployments[{symbol}_Token] + active.token).
        DeploymentRecorder._recordToken(vm, selectorName, chainNameIdentifier, tokenConfig.symbol, tokenAddress);
        console.log("");
        DeploymentRecorder._logResolution(vm, string.concat(chainNameIdentifier, "_TOKEN"), tokenAddress);
        console.log("========================================");
        console.log("");
    }

    /// @dev Plain CREATE unless CREATE3_SALT_TAG is set. Through CreateX the constructor's msg.sender is a
    ///      throwaway proxy, so the owner and CCIP admin are passed explicitly as the broadcaster.
    function _deploy(BaseERC20.ConstructorParams memory params, address broadcaster)
        internal
        returns (CrossChainToken)
    {
        string memory tag = vm.envOr("CREATE3_SALT_TAG", string(""));
        if (bytes(tag).length == 0) return new CrossChainToken(params, broadcaster, address(0));

        require(bytes(tag).length <= 11, "CREATE3_SALT_TAG must be at most 11 bytes");
        require(address(CREATEX).code.length != 0, "CreateX is not deployed on this chain");
        if (params.ccipAdmin == address(0)) params.ccipAdmin = broadcaster;
        bytes32 salt = bytes32(abi.encodePacked(broadcaster, bytes1(0x00), bytes11(bytes(tag))));
        // CreateX guards a sender-protected salt without chain-ID protection as keccak256(abi.encode(sender, salt)).
        address predicted = CREATEX.computeCreate3Address(keccak256(abi.encode(broadcaster, salt)), address(CREATEX));
        console.log(string.concat("  CREATE3 salt:                 ", vm.toString(salt)));
        console.log(string.concat("  CREATE3 address:              ", vm.toString(predicted)));
        require(predicted.code.length == 0, "CREATE3 address already has code");

        bytes memory initCode =
            abi.encodePacked(type(CrossChainToken).creationCode, abi.encode(params, broadcaster, broadcaster));
        address deployed = CREATEX.deployCreate3(salt, initCode);
        require(deployed == predicted, "CREATE3 deployed at an unexpected address");
        return CrossChainToken(deployed);
    }

    /// @dev Reads token parameters from env vars (with JSON config as fallback), logs them,
    /// and returns a TokenConfig struct ready for deployment.
    /// @param tokenConfigPath Absolute path to the token JSON config file (e.g. `script/input/token.json`)
    /// @return config Populated TokenConfig struct with name, symbol, decimals, maxSupply, and preMint
    function _loadTokenConfig(string memory tokenConfigPath) internal view returns (TokenConfig memory config) {
        config.name = vm.envOr("TOKEN_NAME", HelperUtils._getStringFromJson(vm, tokenConfigPath, ".name"));
        config.symbol = vm.envOr("TOKEN_SYMBOL", HelperUtils._getStringFromJson(vm, tokenConfigPath, ".symbol"));
        config.decimals =
            uint8(vm.envOr("TOKEN_DECIMALS", HelperUtils._getUintFromJson(vm, tokenConfigPath, ".decimals")));
        config.maxSupply = vm.envOr("TOKEN_MAX_SUPPLY", HelperUtils._getUintFromJson(vm, tokenConfigPath, ".maxSupply"));
        config.preMint = vm.envOr("TOKEN_PRE_MINT", HelperUtils._getUintFromJson(vm, tokenConfigPath, ".preMint"));
        config.preMintRecipient = vm.envOr("TOKEN_PRE_MINT_RECIPIENT", address(0));
        config.ccipAdmin = vm.envOr("CCIP_ADMIN_ADDRESS", address(0));

        console.log("Token Parameters:");
        console.log(string.concat("  Name:                         ", config.name));
        console.log(string.concat("  Symbol:                       ", config.symbol));
        console.log(string.concat("  Decimals:                     ", vm.toString(config.decimals)));
        console.log(string.concat("  Max Supply:                   ", vm.toString(config.maxSupply)));
        console.log(string.concat("  Pre-mint:                     ", vm.toString(config.preMint)));
        console.log("");
    }
}
