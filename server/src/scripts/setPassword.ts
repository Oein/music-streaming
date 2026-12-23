// Usage: tsx src/scripts/setPassword.ts <username> <password>
// Creates or recovers an administrator account.
import { hashPassword } from "../auth/auth.js";
import { prisma } from "../db/client.js";

async function main() {
  const [username, password] = process.argv.slice(2);
  if (!username || !password) {
    console.error("Usage: tsx src/scripts/setPassword.ts <username> <password>");
    process.exit(1);
  }
  const passwordHash = await hashPassword(password);
  await prisma.user.upsert({
    where: { username },
    update: { passwordHash, isAdmin: true },
    create: { username, passwordHash, isAdmin: true },
  });
  console.log(`User "${username}" saved.`);
}

main()
  .catch((e) => {
    console.error(e);
    process.exit(1);
  })
  .finally(() => prisma.$disconnect());
