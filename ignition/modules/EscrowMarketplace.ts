import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

export default buildModule("EscrowMarketplaceModule", (m) => {
  // Permit2 合約地址（各網路通用）
  const permit2Address = m.getParameter("permit2", "0x000000000022D473030F116dDEE9F6B43aC78BA3");
  
  // 初始擁有者地址（部署者）
  const initialOwner = m.getParameter("initialOwner", "0x455988262128eE1a3B82Ff11AE42659F730B7ad8");

  const escrowMarketplace = m.contract("EscrowMarketplace", [
    permit2Address,
    initialOwner,
  ]);

  return { escrowMarketplace };
});
