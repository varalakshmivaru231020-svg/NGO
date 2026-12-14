import { BadRequestException, NotFoundException } from '@nestjs/common';
import { Prisma, PrismaClient } from '@prisma/client';

type Db = PrismaClient | Prisma.TransactionClient;

// Expense statuses that count as real money spent. RECLASSIFIED = an old
// expense that was really an internal transfer (kept for history only).
export const SPENT_STATUSES = ['COMPLETED', 'PENDING'];

/** Amount of a transfer already used by linked expenses (optionally ignoring one expense being edited). */
export async function utilizedOf(db: Db, transferId: string, exceptExpenseId?: string) {
  const agg = await db.expense.aggregate({
    where: {
      fundTransferId: transferId,
      status: { in: SPENT_STATUSES },
      ...(exceptExpenseId ? { NOT: { id: exceptExpenseId } } : {}),
    },
    _sum: { amount: true },
  });
  return agg._sum.amount ?? 0;
}

/** Throws unless `amount` more can be spent from the transfer. */
export async function assertCanAllocate(db: Db, transferId: string, amount: number, exceptExpenseId?: string) {
  const t = await db.fundTransfer.findUnique({ where: { id: transferId }, select: { amount: true, status: true, transferNo: true } });
  if (!t) throw new NotFoundException('Linked fund transfer not found');
  if (t.status !== 'COMPLETED') throw new BadRequestException(`Transfer ${t.transferNo} is ${t.status} - only completed transfers can fund expenses`);
  const used = await utilizedOf(db, transferId, exceptExpenseId);
  const remaining = t.amount - used;
  if (amount > remaining) {
    throw new BadRequestException(
      `Only ₹${remaining.toLocaleString('en-IN')} is left of transfer ${t.transferNo} (₹${t.amount.toLocaleString('en-IN')}) - this expense is ₹${amount.toLocaleString('en-IN')}`,
    );
  }
}

/** Race-free yearly sequence (same table the staff / donor codes use). */
export async function nextSeq(db: PrismaClient, key: string): Promise<number> {
  return db.$transaction(async (tx) => {
    await tx.$executeRaw`INSERT IGNORE INTO sequence_counters (\`key\`, seq) VALUES (${key}, 0)`;
    const rows = await tx.$queryRaw<{ seq: number }[]>`SELECT seq FROM sequence_counters WHERE \`key\` = ${key} FOR UPDATE`;
    const next = Number(rows[0].seq) + 1;
    await tx.$executeRaw`UPDATE sequence_counters SET seq = ${next} WHERE \`key\` = ${key}`;
    return next;
  });
}
