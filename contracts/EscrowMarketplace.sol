// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

interface IPermit2 {
    struct TokenPermissions {
        address token;
        uint256 amount;
    }

    struct PermitTransferFrom {
        TokenPermissions permitted;
        uint256 nonce;
        uint256 deadline;
    }

    struct SignatureTransferDetails {
        address to;
        uint256 requestedAmount;
    }

    function permitTransferFrom(
        PermitTransferFrom memory permit,
        SignatureTransferDetails calldata transferDetails,
        address owner,
        bytes calldata signature
    ) external;
}

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract EscrowMarketplace is ReentrancyGuard, Ownable {
    // Permit2 contract address (Mainnet: 0x000000000022D473030F116dDEE9F6B43aC78BA3)
    IPermit2 public immutable permit2;
    
    // Platform fee (in basis points, e.g., 250 = 2.5%)
    uint256 public platformFee = 250;
    uint256 public constant FEE_DENOMINATOR = 10000;
    
    // Order status enum - MVP only needs Created and Completed
    enum OrderStatus {
        Created,
        Completed
    }
    
    // Order structure
    struct Order {
        address buyer;
        address seller;
        address token;
        uint256 amount;
        uint256 createdAt;
        OrderStatus status;
        string itemDescription;
    }
    
    // Mapping from orderId to Order
    mapping(uint256 => Order) public orders;
    uint256 public nextOrderId;
    
    // Events
    event OrderCreated(
        uint256 indexed orderId,
        address indexed buyer,
        address indexed seller,
        address token,
        uint256 amount
    );
    
    event FundReleased(
        uint256 indexed orderId,
        address indexed seller,
        uint256 amount,
        uint256 platformFeeAmount
    );
    
    event PlatformFeeUpdated(uint256 newFee);
    
    // Modifiers
    modifier onlyBuyer(uint256 orderId) {
        require(orders[orderId].buyer == msg.sender, "Only buyer can call");
        _;
    }
    
    modifier orderExists(uint256 orderId) {
        require(orders[orderId].createdAt != 0, "Order does not exist");
        _;
    }
    
    constructor(address _permit2, address initialOwner) Ownable(initialOwner) {
        require(_permit2 != address(0), "Invalid Permit2 address");
        // Note: Ownable constructor already checks initialOwner != address(0)
        permit2 = IPermit2(_permit2);
    }
    
    /**
     * @dev Create a new escrow order using Permit2 signature
     * @param seller Address of the seller
     * @param token ERC20 token address (e.g., USDC)
     * @param amount Amount to be escrowed
     * @param itemDescription Description of the item being purchased
     * @param permit Permit2 transfer data
     * @param signature Buyer's signature for Permit2
     */
    function createOrder(
        address seller,
        address token,
        uint256 amount,
        string calldata itemDescription,
        IPermit2.PermitTransferFrom calldata permit,
        bytes calldata signature
    ) external nonReentrant returns (uint256 orderId) {
        require(seller != address(0), "Invalid seller address");
        require(seller != msg.sender, "Buyer cannot be seller");
        require(amount > 0, "Amount must be greater than 0");
        require(bytes(itemDescription).length > 0, "Item description required");
        
        // Verify permit data matches order data
        require(permit.permitted.token == token, "Token mismatch");
        require(permit.permitted.amount == amount, "Amount mismatch");
        
        // Create order
        orderId = nextOrderId++;
        orders[orderId] = Order({
            buyer: msg.sender,
            seller: seller,
            token: token,
            amount: amount,
            createdAt: block.timestamp,
            status: OrderStatus.Created,
            itemDescription: itemDescription
        });
        
        // Transfer funds from buyer to this contract using Permit2
        IPermit2.SignatureTransferDetails memory transferDetails = 
            IPermit2.SignatureTransferDetails({
                to: address(this),
                requestedAmount: amount
            });
        
        permit2.permitTransferFrom(
            permit,
            transferDetails,
            msg.sender,
            signature
        );
        
        emit OrderCreated(
            orderId,
            msg.sender,
            seller,
            token,
            amount
        );
    }
    
    /**
     * @dev Release funds to seller after buyer confirms receipt
     * @param orderId The order ID to release funds for
     */
    function releaseFund(uint256 orderId) 
        external 
        nonReentrant
        orderExists(orderId)
        onlyBuyer(orderId)
    {
        Order storage order = orders[orderId];
        require(order.status == OrderStatus.Created, "Order already completed");
        
        // Calculate platform fee
        uint256 feeAmount = (order.amount * platformFee) / FEE_DENOMINATOR;
        uint256 sellerAmount = order.amount - feeAmount;
        
        // Update order status
        order.status = OrderStatus.Completed;
        
        // Transfer funds
        IERC20 token = IERC20(order.token);
        require(token.transfer(order.seller, sellerAmount), "Transfer to seller failed");
        
        if (feeAmount > 0) {
            require(token.transfer(owner(), feeAmount), "Fee transfer failed");
        }
        
        emit FundReleased(orderId, order.seller, sellerAmount, feeAmount);
    }
    
    /**
     * @dev Update platform fee (only owner)
     * @param newFee New fee in basis points
     */
    function updatePlatformFee(uint256 newFee) external onlyOwner {
        require(newFee <= 1000, "Fee too high"); // Max 10%
        platformFee = newFee;
        emit PlatformFeeUpdated(newFee);
    }
    
    /**
     * @dev Get order details
     * @param orderId The order ID
     */
    function getOrder(uint256 orderId) 
        external 
        view 
        orderExists(orderId)
        returns (Order memory) 
    {
        return orders[orderId];
    }
    
    /**
     * @dev Emergency withdrawal (only owner, for stuck funds)
     * @param token Token address
     * @param amount Amount to withdraw
     */
    function emergencyWithdraw(address token, uint256 amount) 
        external 
        onlyOwner 
    {
        IERC20(token).transfer(owner(), amount);
    }
}
