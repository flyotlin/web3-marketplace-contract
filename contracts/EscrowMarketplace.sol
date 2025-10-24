// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import { ISignatureTransfer } from "../lib/permit2/src/interfaces/ISignatureTransfer.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";


contract EscrowMarketplace is ReentrancyGuard, Ownable {
    // Permit2 contract address (Mainnet: 0x000000000022D473030F116dDEE9F6B43aC78BA3)
    ISignatureTransfer public immutable permit2;
    
    // Platform fee (in basis points, e.g., 250 = 2.5%)
    uint256 public platformFee = 250;
    uint256 public constant FEE_DENOMINATOR = 10000;
    
    // Order status enum
    enum OrderStatus {
        Listed,      // 0 - 商品上架中（buyer = address(0)）
        Created,     // 1 - 訂單已創建（buyer 已付款）
        Completed    // 2 - 已完成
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
        uint256 amount,
        string itemDescription
    );
    
    event FundReleased(
        uint256 indexed orderId,
        address indexed seller,
        uint256 amount,
        uint256 platformFeeAmount
    );
    
    event PlatformFeeUpdated(uint256 newFee);
    
    event ListingCreated(
        uint256 indexed orderId,
        address indexed seller,
        address token,
        uint256 price,
        string itemDescription
    );
    
    event ListingPurchased(
        uint256 indexed orderId,
        address indexed buyer,
        address indexed seller,
        uint256 amount
    );
    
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
        permit2 = ISignatureTransfer(_permit2);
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
        ISignatureTransfer.PermitTransferFrom memory permit,
        bytes calldata signature
    ) external nonReentrant returns (uint256 orderId) {
        // Basic parameter validation
        require(seller != address(0), "Invalid seller address");
        require(seller != msg.sender, "Buyer cannot be seller");
        require(token != address(0), "Invalid token address");
        require(amount > 0, "Amount must be greater than 0");
        require(bytes(itemDescription).length > 0, "Item description required");
        
        // Verify permit data matches order data
        require(permit.permitted.token == token, "Token mismatch");
        require(permit.permitted.amount == amount, "Amount mismatch");
        
        // Verify permit deadline hasn't expired (fail early with clear error)
        require(permit.deadline >= block.timestamp, "Permit expired");
        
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
        // Note: Creating transferDetails as a struct and passing to permitTransferFrom
        // The Permit2 contract expects calldata, and Solidity will handle the conversion
        permit2.permitTransferFrom(
            permit,
            ISignatureTransfer.SignatureTransferDetails({
                to: address(this),
                requestedAmount: amount
            }),
            msg.sender,
            signature
        );
        
        emit OrderCreated(
            orderId,
            msg.sender,
            seller,
            token,
            amount,
            itemDescription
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
     * @dev Seller creates a listing (商品上架)
     * @param token ERC20 token address (e.g., USDC)
     * @param price Price of the item
     * @param itemDescription Description of the item
     */
    function createListing(
        address token,
        uint256 price,
        string calldata itemDescription
    ) external returns (uint256 orderId) {
        require(token != address(0), "Invalid token address");
        require(price > 0, "Price must be greater than 0");
        require(bytes(itemDescription).length > 0, "Item description required");
        
        // Create listing with buyer = address(0)
        orderId = nextOrderId++;
        orders[orderId] = Order({
            buyer: address(0),      // 上架狀態時 buyer 為 0x0
            seller: msg.sender,
            token: token,
            amount: price,
            createdAt: block.timestamp,
            status: OrderStatus.Listed,
            itemDescription: itemDescription
        });
        
        emit ListingCreated(orderId, msg.sender, token, price, itemDescription);
    }
    
    /**
     * @dev Buyer purchases a listing (購買上架商品)
     * @param orderId The listing ID to purchase
     * @param permit Permit2 transfer data
     * @param signature Buyer's signature for Permit2
     */
    function buyListing(
        uint256 orderId,
        ISignatureTransfer.PermitTransferFrom memory permit,
        bytes calldata signature
    ) external nonReentrant orderExists(orderId) {
        Order storage order = orders[orderId];
        
        // Verify listing is active
        require(order.status == OrderStatus.Listed, "Not an active listing");
        require(order.buyer == address(0), "Listing already purchased");
        require(order.seller != msg.sender, "Seller cannot buy own listing");
        
        // Verify permit data matches listing data
        require(permit.permitted.token == order.token, "Token mismatch");
        require(permit.permitted.amount == order.amount, "Amount mismatch");
        require(permit.deadline >= block.timestamp, "Permit expired");
        
        // Update order: set buyer and change status to Created
        order.buyer = msg.sender;
        order.status = OrderStatus.Created;
        
        // Transfer funds from buyer to this contract using Permit2
        permit2.permitTransferFrom(
            permit,
            ISignatureTransfer.SignatureTransferDetails({
                to: address(this),
                requestedAmount: order.amount
            }),
            msg.sender,
            signature
        );
        
        emit ListingPurchased(orderId, msg.sender, order.seller, order.amount);
    }
    
    /**
     * @dev Get all active listings (查詢所有上架中的商品)
     * @return activeListings Array of order IDs with Listed status
     */
    function getActiveListings() external view returns (uint256[] memory) {
        // Count active listings
        uint256 count = 0;
        for (uint256 i = 0; i < nextOrderId; i++) {
            if (orders[i].status == OrderStatus.Listed && orders[i].buyer == address(0)) {
                count++;
            }
        }
        
        // Create array and populate
        uint256[] memory activeListings = new uint256[](count);
        uint256 index = 0;
        for (uint256 i = 0; i < nextOrderId; i++) {
            if (orders[i].status == OrderStatus.Listed && orders[i].buyer == address(0)) {
                activeListings[index] = i;
                index++;
            }
        }
        
        return activeListings;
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
