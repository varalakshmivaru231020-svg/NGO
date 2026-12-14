import { BadRequestException, ConflictException, Injectable, Logger, NotFoundException, OnModuleInit } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { PrismaService } from '../prisma/prisma.service';
import type { SessionUser } from '../approvals/approvals.service';
import { paginate, paginatedResponse } from '../common/dto/pagination.dto';
import { SPENT_STATUSES, nextSeq } from './utilization';
import {
  CreateBankAccountDto, CreateFundTransferDto, FundTransferQueryDto, ReclassifyExpenseDto,
  UpdateBankAccountDto, UpdateFundTransferDto,
} from './dto/fund-transfer.dto';

// Internal transfers between the trust's own bank accounts (contra entries).
// They never touch income, donation or expense totals: they only move
// balance from one account to another, so the combined balance is unchanged.
@Injectable()
export class FundTransfersService implements OnModuleInit {
  private readonly logger = new Logger(FundTransfersService.name);
  constructor(private prisma: PrismaService) {}

  async onModuleInit() {
    try {
      if (await this.prisma.bankAccount.count()) return;
      await this.prisma.bankAccount.createMany({
        data: [{ name: 'Current Account', type: 'CURRENT' }, { name: 'Savings Account', type: 'SAVINGS' }],
      });
    } catch (e) {
      this.logger.warn(`Could not seed bank accounts: ${(e as Error).message}`);
    }
  }

  // ── bank accounts ────────────────────────────────────────────────────
  /** Balance = opening + adjustments + transfers in − transfers out − expenses paid from it. */
  async accounts(includeInactive = false) {
    const accounts = await this.prisma.bankAccount.findMany({
      where: includeInactive ? {} : { isActive: true }, orderBy: { createdAt: 'asc' },
    });
    const [ins, outs, spent] = await Promise.all([
      this.prisma.fundTransfer.groupBy({ by: ['toAccountId'], where: { status: 'COMPLETED' }, _sum: { amount: true } }),
      this.prisma.fundTransfer.groupBy({ by: ['fromAccountId'], where: { status: 'COMPLETED' }, _sum: { amount: true } }),
      this.prisma.expense.groupBy({ by: ['bankAccountId'], where: { status: 'COMPLETED', bankAccountId: { not: null } }, _sum: { amount: true } }),
    ]);
    const map = (rows: any[], key: string) => Object.fromEntries(rows.map((r) => [r[key], r._sum.amount ?? 0]));
    const inM = map(ins, 'toAccountId'), outM = map(outs, 'fromAccountId'), spM = map(spent, 'bankAccountId');
    return accounts.map((a) => {
      const transfersIn = inM[a.id] ?? 0, transfersOut = outM[a.id] ?? 0, expenses = spM[a.id] ?? 0;
      return { ...a, transfersIn, transfersOut, expenses,
        balance: a.openingBalance + a.adjustments + transfersIn - transfersOut - expenses };
    });
  }

  createAccount(dto: CreateBankAccountDto) {
    return this.prisma.bankAccount.create({ data: { ...dto, name: dto.name.trim() } });
  }

  async updateAccount(id: string, dto: UpdateBankAccountDto) {
    if (!(await this.prisma.bankAccount.findUnique({ where: { id } }))) throw new NotFoundException('Bank account not found');
    return this.prisma.bankAccount.update({ where: { id }, data: dto });
  }

  // ── transfers ────────────────────────────────────────────────────────
  private include = {
    fromAccount: { select: { id: true, name: true, type: true } },
    toAccount: { select: { id: true, name: true, type: true } },
  };
  // List rows leave out the (possibly multi-MB) document — see the MySQL
  // sort-buffer note: never ORDER BY over rows carrying big blobs.
  private listSelect = {
    ...Object.fromEntries(Object.keys(Prisma.FundTransferScalarFieldEnum).filter((k) => k !== 'document').map((k) => [k, true])),
    ...this.include,
  } as Prisma.FundTransferSelect;

  private where(q: Partial<FundTransferQueryDto>): Prisma.FundTransferWhereInput {
    const where: Prisma.FundTransferWhereInput = {};
    if (q.search) where.OR = [{ transferNo: { contains: q.search } }, { utr: { contains: q.search } }, { purpose: { contains: q.search } }];
    if (q.status) where.status = q.status;
    if (q.fundCategory) where.fundCategory = q.fundCategory;
    if (q.accountId) where.AND = [{ OR: [{ fromAccountId: q.accountId }, { toAccountId: q.accountId }] }];
    if (q.from || q.to) where.date = { ...(q.from ? { gte: new Date(q.from) } : {}), ...(q.to ? { lte: new Date(q.to) } : {}) };
    return where;
  }

  private async utilizedMap(ids: string[]) {
    if (!ids.length) return {} as Record<string, { utilized: number; count: number }>;
    const rows = await this.prisma.expense.groupBy({
      by: ['fundTransferId'], where: { fundTransferId: { in: ids }, status: { in: SPENT_STATUSES } },
      _sum: { amount: true }, _count: true,
    });
    return Object.fromEntries(rows.map((r) => [r.fundTransferId!, { utilized: r._sum.amount ?? 0, count: r._count }]));
  }

  private withUtil<T extends { id: string; amount: number }>(t: T, m: Record<string, { utilized: number; count: number }>) {
    const u = m[t.id] ?? { utilized: 0, count: 0 };
    return { ...t, hasDocument: undefined as any, utilized: u.utilized, remaining: t.amount - u.utilized, expenseCount: u.count };
  }

  async findAll(q: FundTransferQueryDto) {
    const { page = 1, limit = 20 } = q;
    const where = this.where(q);
    const [rows, total] = await Promise.all([
      this.prisma.fundTransfer.findMany({ where, select: this.listSelect, ...paginate(page, limit), orderBy: { date: 'desc' } }),
      this.prisma.fundTransfer.count({ where }),
    ]);
    const withDoc = new Set((await this.prisma.fundTransfer.findMany({
      where: { id: { in: rows.map((r: any) => r.id) }, document: { not: null } }, select: { id: true },
    })).map((r) => r.id));
    const m = await this.utilizedMap(rows.map((r: any) => r.id));
    const data = rows.map((r: any) => ({ ...this.withUtil(r, m), hasDocument: withDoc.has(r.id) }));
    return paginatedResponse(data, total, page, limit);
  }

  /** Summary cards; honours the same filters as the list. */
  async summary(q: Partial<FundTransferQueryDto>) {
    const where: Prisma.FundTransferWhereInput = { ...this.where(q), status: 'COMPLETED' };
    const transfers = await this.prisma.fundTransfer.findMany({ where, select: { id: true, amount: true } });
    const m = await this.utilizedMap(transfers.map((t) => t.id));
    const totalTransferred = transfers.reduce((a, t) => a + t.amount, 0);
    const totalUtilized = transfers.reduce((a, t) => a + (m[t.id]?.utilized ?? 0), 0);
    const accounts = await this.accounts();
    const bal = (type: string) => accounts.filter((a) => a.type === type).reduce((s, a) => s + a.balance, 0);
    return {
      totalTransferred, totalUtilized, remaining: totalTransferred - totalUtilized,
      currentBalance: bal('CURRENT'), savingsBalance: bal('SAVINGS'),
      combinedBalance: accounts.reduce((s, a) => s + a.balance, 0),
      transferCount: await this.prisma.fundTransfer.count({ where: this.where(q) }),
      accounts,
    };
  }

  async findOne(id: string) {
    const t = await this.prisma.fundTransfer.findUnique({
      where: { id },
      include: { ...this.include, expenses: { include: { category: true, bankAccount: { select: { name: true } } }, orderBy: { date: 'asc' } } },
    });
    if (!t) throw new NotFoundException('Fund transfer not found');
    const spent = t.expenses.filter((e) => SPENT_STATUSES.includes(e.status));
    const utilized = spent.reduce((a, e) => a + e.amount, 0);
    return { ...t, utilized, remaining: t.amount - utilized, expenseCount: spent.length };
  }

  /** Expense pickers: completed transfers with money left. */
  async open() {
    const rows = await this.prisma.fundTransfer.findMany({
      where: { status: 'COMPLETED' }, select: { id: true, transferNo: true, amount: true, date: true, purpose: true, fundCategory: true, ...this.include },
      orderBy: { date: 'desc' }, take: 300,
    });
    const m = await this.utilizedMap(rows.map((r) => r.id));
    return rows.map((r) => this.withUtil(r, m)).filter((r) => r.remaining > 0);
  }

  private async validate(dto: Partial<CreateFundTransferDto>, exceptId?: string) {
    if (dto.fromAccountId && dto.fromAccountId === dto.toAccountId)
      throw new BadRequestException('From and To accounts must be different');
    for (const id of [dto.fromAccountId, dto.toAccountId]) {
      if (id && !(await this.prisma.bankAccount.findUnique({ where: { id } }))) throw new NotFoundException('Bank account not found');
    }
    const utr = dto.utr?.trim();
    if (utr) {
      const dup = await this.prisma.fundTransfer.findFirst({
        where: { utr, status: { not: 'CANCELLED' }, ...(exceptId ? { NOT: { id: exceptId } } : {}) }, select: { transferNo: true },
      });
      if (dup) throw new ConflictException(`UTR ${utr} is already recorded on transfer ${dup.transferNo}`);
    }
  }

  private audit(tx: Prisma.TransactionClient | PrismaService, user: SessionUser, action: string, id: string, oldV: unknown, newV: unknown) {
    const strip = (v: any) => (v && typeof v === 'object' ? { ...v, document: v.document ? '[file]' : v.document } : v);
    return tx.auditLog.create({
      data: { userId: user?.id ?? null, action, entity: 'FundTransfer', entityId: id,
        oldValue: oldV ? JSON.stringify(strip(oldV)) : null, newValue: newV ? JSON.stringify(strip(newV)) : null },
    });
  }

  private async nextNo(date: Date) {
    const y = date.getFullYear();
    return `FT/${y}/${String(await nextSeq(this.prisma, `fund-transfer-${y}`)).padStart(6, '0')}`;
  }

  async create(dto: CreateFundTransferDto, user: SessionUser) {
    await this.validate(dto);
    const date = dto.date ? new Date(dto.date) : new Date();
    const transferNo = await this.nextNo(date);
    const t = await this.prisma.fundTransfer.create({
      data: { ...dto, transferNo, date, utr: dto.utr?.trim() || null, enteredBy: dto.enteredBy || user?.name || user?.email || null },
      include: this.include,
    });
    await this.audit(this.prisma, user, 'CREATE', t.id, null, t);
    return t;
  }

  async update(id: string, dto: UpdateFundTransferDto, user: SessionUser) {
    const cur = await this.findOne(id);
    await this.validate({ fromAccountId: dto.fromAccountId ?? cur.fromAccountId, toAccountId: dto.toAccountId ?? cur.toAccountId, utr: dto.utr }, id);
    if (dto.amount !== undefined && dto.amount < cur.utilized)
      throw new BadRequestException(`₹${cur.utilized.toLocaleString('en-IN')} of this transfer is already used by expenses - the amount can't be lower`);
    if (dto.status && dto.status !== 'COMPLETED' && cur.expenseCount)
      throw new BadRequestException(`${cur.expenseCount} expense(s) are linked to this transfer - unlink them before marking it ${dto.status}`);
    const t = await this.prisma.fundTransfer.update({
      where: { id },
      data: { ...dto, date: dto.date ? new Date(dto.date) : undefined, utr: dto.utr === undefined ? undefined : dto.utr.trim() || null },
      include: this.include,
    });
    const { expenses, ...old } = cur;
    await this.audit(this.prisma, user, 'UPDATE', id, old, t);
    return t;
  }

  // Never hard-deleted (history must stay): cancelling takes it out of
  // every balance and summary.
  cancel(id: string, user: SessionUser) { return this.update(id, { status: 'CANCELLED' }, user); }

  async document(id: string) {
    const t = await this.prisma.fundTransfer.findUnique({ where: { id }, select: { id: true, document: true, documentName: true } });
    if (!t) throw new NotFoundException('Fund transfer not found');
    return t;
  }

  async history(id: string) {
    const logs = await this.prisma.auditLog.findMany({
      where: { entity: 'FundTransfer', entityId: id }, include: { user: { select: { name: true, email: true } } }, orderBy: { createdAt: 'desc' },
    });
    return logs.map((l) => ({ at: l.createdAt, action: l.action, by: l.user?.name ?? l.user?.email ?? null,
      old: l.oldValue ? JSON.parse(l.oldValue) : null, new: l.newValue ? JSON.parse(l.newValue) : null }));
  }

  /** Fund Utilization Report: every transfer with how its money was spent. */
  async utilization(q: Partial<FundTransferQueryDto>) {
    const rows = await this.prisma.fundTransfer.findMany({
      where: { ...this.where(q), status: q.status ?? 'COMPLETED' },
      select: { ...this.listSelect, expenses: { where: { status: { in: SPENT_STATUSES } },
        select: { id: true, voucherNo: true, date: true, paidTo: true, purpose: true, amount: true, category: { select: { label: true } } } } },
      orderBy: { date: 'desc' }, take: 1000,
    });
    const data = rows.map((r: any) => {
      const utilized = r.expenses.reduce((a: number, e: any) => a + e.amount, 0);
      const byCategory: Record<string, number> = {};
      for (const e of r.expenses) byCategory[e.category.label] = (byCategory[e.category.label] ?? 0) + e.amount;
      return { ...r, utilized, remaining: r.amount - utilized, byCategory };
    });
    const totalTransferred = data.reduce((a, r) => a + r.amount, 0);
    const totalUtilized = data.reduce((a, r) => a + r.utilized, 0);
    return { totalTransferred, totalUtilized, remaining: totalTransferred - totalUtilized, rows: data };
  }

  /**
   * Correct an expense that was really an internal transfer: a transfer is
   * created with the same amount/date, and the expense is kept (status
   * RECLASSIFIED) so history isn't lost, but drops out of expense totals.
   */
  async reclassifyExpense(expenseId: string, dto: ReclassifyExpenseDto, user: SessionUser) {
    const e = await this.prisma.expense.findUnique({ where: { id: expenseId }, include: { category: true } });
    if (!e) throw new NotFoundException('Expense not found');
    if (e.status === 'RECLASSIFIED') throw new ConflictException(`${e.voucherNo} was already reclassified`);
    if (e.salaryPaymentId) throw new BadRequestException('This expense is a salary payment - it cannot be an internal transfer');
    await this.validate({ fromAccountId: dto.fromAccountId, toAccountId: dto.toAccountId, utr: dto.utr || e.reference || undefined });
    const transferNo = await this.nextNo(e.date);
    return this.prisma.$transaction(async (tx) => {
      const t = await tx.fundTransfer.create({
        data: {
          transferNo, date: e.date, fromAccountId: dto.fromAccountId, toAccountId: dto.toAccountId, amount: e.amount,
          purpose: e.purpose, fundCategory: e.category.label, paymentMode: e.paymentMode, utr: dto.utr?.trim() || e.reference || null,
          remarks: `Reclassified from expense ${e.voucherNo}${dto.reason ? ` - ${dto.reason}` : ''}`,
          enteredBy: user?.name || user?.email || null, reclassifiedFromExpenseId: e.id,
        },
      });
      await tx.expense.update({
        where: { id: e.id },
        data: { status: 'RECLASSIFIED', fundTransferId: null,
          notes: `${e.notes ?? ''}\nReclassified as internal transfer ${transferNo}${dto.reason ? ` (${dto.reason})` : ''}`.trim() },
      });
      await tx.auditLog.create({
        data: { userId: user?.id ?? null, action: 'RECLASSIFY', entity: 'Expense', entityId: e.id,
          oldValue: JSON.stringify(e), newValue: JSON.stringify({ transferNo, transferId: t.id, reason: dto.reason ?? null }) },
      });
      await this.audit(tx, user, 'CREATE', t.id, null, t);
      return t;
    });
  }
}
