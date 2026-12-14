import { BadRequestException, ConflictException, Injectable, NotFoundException } from '@nestjs/common';
import { Prisma, StaffSalary, StaffSalaryPayment } from '@prisma/client';
import { PrismaService } from '../prisma/prisma.service';
import type { SessionUser } from '../approvals/approvals.service';
import { assertCanAllocate } from '../fund-transfers/utilization';
import { PaymentHistoryQueryDto, PayrollQueryDto, RecordSalaryPaymentDto, VoidPaymentDto } from './dto/payroll.dto';

type SalaryWithPayments = StaffSalary & { payments: StaffSalaryPayment[] };

export type PayStatus = 'PAID' | 'PARTIAL' | 'UNPAID';

// Payroll is a view over the existing StaffSalary months (what payslips print
// from) plus StaffSalaryPayment rows. Nothing about a salary month is copied,
// so the staff profile and this dashboard always show the same numbers.
@Injectable()
export class PayrollService {
  constructor(private prisma: PrismaService) {}

  // ── figures for one salary month ─────────────────────────────────────
  static figures(s: SalaryWithPayments) {
    const basic = s.basic;
    const allowances = s.hra + s.allowances + s.overtime + s.bonus;
    const deductions = s.leaveDeduction + s.pf + s.advance + s.otherDeduction;
    const net = basic + allowances - deductions;
    const live = s.payments.filter((p) => !p.voidedAt);
    // Months marked PAID before payments were tracked have no payment rows:
    // they count as paid in full so old records don't suddenly look unpaid.
    const legacyPaid = s.payments.length === 0 && s.status === 'PAID';
    const paid = legacyPaid ? net : live.reduce((a, p) => a + p.amount, 0);
    const balance = Math.max(net - paid, 0);
    const status: PayStatus = net > 0 && balance === 0 ? 'PAID' : paid > 0 ? 'PARTIAL' : net === 0 ? 'PAID' : 'UNPAID';
    const last = [...live].sort((a, b) => +b.paidOn - +a.paidOn)[0];
    return {
      salaryId: s.id, month: s.month, basic, allowances, deductions, net, paid, balance, status,
      lastPaidOn: last?.paidOn ?? (legacyPaid ? s.paidOn : null),
      lastPaymentMode: last?.paymentMode ?? (legacyPaid ? s.paymentMode : null),
      paymentCount: live.length,
    };
  }

  /** Stored status mirrors the payments, so the staff profile list shows the same thing. */
  private async syncStatus(tx: Prisma.TransactionClient, salaryId: string) {
    const s = await tx.staffSalary.findUniqueOrThrow({ where: { id: salaryId }, include: { payments: true } });
    const f = PayrollService.figures(s);
    const stored = f.status === 'UNPAID' ? 'PENDING' : f.status;
    const live = s.payments.filter((p) => !p.voidedAt);
    if (live.length === 0 && s.payments.length === 0) return f; // legacy row — leave as entered
    await tx.staffSalary.update({
      where: { id: salaryId },
      data: { status: stored, paidOn: f.lastPaidOn, paymentMode: f.lastPaymentMode },
    });
    return f;
  }

  // ── month dashboard ──────────────────────────────────────────────────
  async month(q: PayrollQueryDto) {
    const staffWhere: Prisma.StaffWhereInput = {
      OR: [{ status: 'ACTIVE' }, { salaries: { some: { month: q.month } } }],
    };
    const staff = await this.prisma.staff.findMany({
      where: staffWhere,
      select: {
        id: true, staffCode: true, name: true, designation: true, status: true,
        basicSalary: true, hra: true, allowances: true,
        salaries: { where: { month: q.month }, include: { payments: true } },
      },
      orderBy: { name: 'asc' },
    });

    let rows = staff.map((st) => {
      const s = st.salaries[0];
      const base = { staffId: st.id, staffCode: st.staffCode, name: st.name, designation: st.designation, staffStatus: st.status };
      if (s) return { ...base, generated: true, ...PayrollService.figures(s) };
      // No salary month recorded yet: show what the salary structure says is due.
      const allowances = st.hra + st.allowances;
      const net = st.basicSalary + allowances;
      return {
        ...base, generated: false, salaryId: null, month: q.month, basic: st.basicSalary, allowances, deductions: 0,
        net, paid: 0, balance: net, status: (net === 0 ? 'PAID' : 'UNPAID') as PayStatus,
        lastPaidOn: null, lastPaymentMode: null, paymentCount: 0,
      };
    });
    // Staff with no salary at all (volunteers) only clutter the table.
    rows = rows.filter((r) => r.generated || r.net > 0);

    const summary = {
      totalStaff: rows.length,
      totalSalary: rows.reduce((a, r) => a + r.net, 0),
      totalPaid: rows.reduce((a, r) => a + r.paid, 0),
      totalPending: rows.reduce((a, r) => a + r.balance, 0),
      paidCount: rows.filter((r) => r.status === 'PAID').length,
      partialCount: rows.filter((r) => r.status === 'PARTIAL').length,
      unpaidCount: rows.filter((r) => r.status === 'UNPAID').length,
    };

    const s = q.search?.trim().toLowerCase();
    const filtered = rows.filter((r) =>
      (!s || r.name.toLowerCase().includes(s) || r.staffCode.toLowerCase().includes(s)) &&
      (!q.designation || r.designation === q.designation) &&
      (!q.status || r.status === q.status));

    const designations = [...new Set(rows.map((r) => r.designation))].sort();
    return { month: q.month, summary, designations, rows: filtered };
  }

  // ── every month with money still owed ────────────────────────────────
  async pending() {
    const salaries = await this.prisma.staffSalary.findMany({
      include: { payments: true, staff: { select: { id: true, staffCode: true, name: true, designation: true } } },
      orderBy: { month: 'desc' },
    });
    const rows = salaries
      .map((s) => ({ staffId: s.staff.id, staffCode: s.staff.staffCode, name: s.staff.name, designation: s.staff.designation, ...PayrollService.figures(s) }))
      .filter((r) => r.balance > 0);
    const byMonth: Record<string, { month: string; count: number; balance: number }> = {};
    for (const r of rows) {
      byMonth[r.month] ??= { month: r.month, count: 0, balance: 0 };
      byMonth[r.month].count++; byMonth[r.month].balance += r.balance;
    }
    return {
      totalOutstanding: rows.reduce((a, r) => a + r.balance, 0),
      unpaidCount: rows.filter((r) => r.status === 'UNPAID').length,
      partialCount: rows.filter((r) => r.status === 'PARTIAL').length,
      months: Object.values(byMonth).sort((a, b) => b.month.localeCompare(a.month)),
      rows,
    };
  }

  // ── payment history ──────────────────────────────────────────────────
  async payments(q: PaymentHistoryQueryDto) {
    const where: Prisma.StaffSalaryPaymentWhereInput = {};
    if (q.includeVoided !== 'true') where.voidedAt = null;
    if (q.from || q.to) where.paidOn = { ...(q.from ? { gte: new Date(q.from) } : {}), ...(q.to ? { lte: new Date(q.to) } : {}) };
    const salary: Prisma.StaffSalaryWhereInput = {};
    if (q.month) salary.month = q.month;
    if (q.staffId) salary.staffId = q.staffId;
    const staff: Prisma.StaffWhereInput = {};
    if (q.designation) staff.designation = q.designation;
    if (q.search) staff.OR = [{ name: { contains: q.search } }, { staffCode: { contains: q.search } }];
    if (Object.keys(staff).length) salary.staff = staff;
    if (Object.keys(salary).length) where.salary = salary;
    const rows = await this.prisma.staffSalaryPayment.findMany({
      where,
      include: {
        salary: { select: { month: true, staff: { select: { id: true, staffCode: true, name: true, designation: true } } } },
        expense: { select: { id: true, voucherNo: true } },
      },
      orderBy: { paidOn: 'desc' },
      take: 1000,
    });
    return rows.map(({ salary, ...p }) => ({ ...p, month: salary.month, staff: salary.staff }));
  }

  // ── record a payment ─────────────────────────────────────────────────
  private async salaryCategoryId(tx: Prisma.TransactionClient) {
    const existing = await tx.expenseCategory.findFirst({ where: { OR: [{ key: 'staff-salary' }, { key: 'salary' }, { label: 'Staff Salary' }] } });
    if (existing) return existing.id;
    return (await tx.expenseCategory.create({ data: { key: 'staff-salary', label: 'Staff Salary', icon: 'people' } })).id;
  }

  async recordPayment(dto: RecordSalaryPaymentDto, user: SessionUser) {
    const st = await this.prisma.staff.findUnique({ where: { id: dto.staffId } });
    if (!st) throw new NotFoundException('Staff member not found');
    if (dto.bankAccountId && !(await this.prisma.bankAccount.findUnique({ where: { id: dto.bankAccountId } })))
      throw new NotFoundException('Bank account not found');
    const ref = dto.reference?.trim() || null;
    if (ref) {
      const dup = await this.prisma.staffSalaryPayment.findFirst({ where: { reference: ref, voidedAt: null } });
      if (dup) throw new ConflictException(`A salary payment with reference "${ref}" is already recorded`);
    }
    const voucherNo = dto.postAsExpense ? await this.nextVoucherNo() : null;

    return this.prisma.$transaction(async (tx) => {
      // Month not recorded yet → create it from the salary structure, the
      // same way "Add salary" in the profile pre-fills it.
      let salary = await tx.staffSalary.findUnique({ where: { staffId_month: { staffId: st.id, month: dto.month } }, include: { payments: true } });
      if (!salary) {
        salary = await tx.staffSalary.create({
          data: { staffId: st.id, month: dto.month, basic: st.basicSalary, hra: st.hra, allowances: st.allowances },
          include: { payments: true },
        });
      }
      const before = PayrollService.figures(salary);
      if (before.balance <= 0) throw new BadRequestException(`${st.name}'s salary for ${dto.month} is already fully paid`);
      if (dto.amount > before.balance)
        throw new BadRequestException(`Only ₹${before.balance.toLocaleString('en-IN')} is pending for ${st.name} (${dto.month}) - the payment can't be more than that`);

      const paidOn = dto.paidOn ? new Date(dto.paidOn) : new Date();
      const payment = await tx.staffSalaryPayment.create({
        data: {
          salaryId: salary.id, amount: dto.amount, paidOn, paymentMode: dto.paymentMode || 'BANK_TRANSFER',
          reference: ref, bankAccountId: dto.bankAccountId || null, notes: dto.notes || null,
          enteredBy: dto.enteredBy || user?.name || user?.email || null,
        },
      });

      let expense: { voucherNo: string } | null = null;
      if (dto.postAsExpense) {
        if (dto.fundTransferId) await assertCanAllocate(tx, dto.fundTransferId, dto.amount);
        expense = await tx.expense.create({
          data: {
            voucherNo: voucherNo!, categoryId: await this.salaryCategoryId(tx), paidTo: st.name,
            purpose: `Salary ${dto.month} - ${st.staffCode}`, amount: dto.amount,
            paymentMode: ['CASH', 'UPI', 'BANK_TRANSFER', 'CHEQUE', 'CARD'].includes(dto.paymentMode ?? '') ? dto.paymentMode! : 'BANK_TRANSFER',
            reference: ref, preparedBy: payment.enteredBy, approvedBy: user?.name || user?.email || null,
            date: paidOn, bankAccountId: dto.bankAccountId || null, fundTransferId: dto.fundTransferId || null,
            salaryPaymentId: payment.id,
          },
        });
      }
      const after = await this.syncStatus(tx, salary.id);
      await tx.auditLog.create({
        data: { userId: user?.id ?? null, action: 'CREATE', entity: 'StaffSalaryPayment', entityId: payment.id,
          newValue: JSON.stringify({ ...payment, staff: st.staffCode, month: dto.month, expense: expense?.voucherNo }) },
      });
      return { payment, expense, salary: after };
    });
  }

  /** Post an earlier payment to Expenses if it wasn't. Idempotent: never a second expense. */
  async postExpense(paymentId: string, fundTransferId: string | undefined, user: SessionUser) {
    const p = await this.prisma.staffSalaryPayment.findUnique({
      where: { id: paymentId }, include: { expense: true, salary: { include: { staff: true } } },
    });
    if (!p) throw new NotFoundException('Payment not found');
    if (p.voidedAt) throw new BadRequestException('This payment was voided');
    if (p.expense) throw new ConflictException(`Already posted as expense ${p.expense.voucherNo}`);
    const voucherNo = await this.nextVoucherNo();
    return this.prisma.$transaction(async (tx) => {
      if (fundTransferId) await assertCanAllocate(tx, fundTransferId, p.amount);
      return tx.expense.create({
        data: {
          voucherNo, categoryId: await this.salaryCategoryId(tx), paidTo: p.salary.staff.name,
          purpose: `Salary ${p.salary.month} - ${p.salary.staff.staffCode}`, amount: p.amount,
          paymentMode: ['CASH', 'UPI', 'BANK_TRANSFER', 'CHEQUE', 'CARD'].includes(p.paymentMode) ? p.paymentMode : 'BANK_TRANSFER',
          reference: p.reference, preparedBy: p.enteredBy, approvedBy: user?.name || user?.email || null, date: p.paidOn,
          bankAccountId: p.bankAccountId, fundTransferId: fundTransferId || null, salaryPaymentId: p.id,
        },
      });
    });
  }

  // Wrong entries are voided, not deleted; a linked expense is cancelled too.
  async voidPayment(paymentId: string, dto: VoidPaymentDto, user: SessionUser) {
    const p = await this.prisma.staffSalaryPayment.findUnique({ where: { id: paymentId }, include: { expense: true } });
    if (!p) throw new NotFoundException('Payment not found');
    if (p.voidedAt) throw new BadRequestException('Already voided');
    return this.prisma.$transaction(async (tx) => {
      const voided = await tx.staffSalaryPayment.update({
        where: { id: paymentId },
        data: { voidedAt: new Date(), voidedBy: user?.name || user?.email || null, voidReason: dto.reason.trim() },
      });
      if (p.expense) await tx.expense.update({ where: { id: p.expense.id }, data: { status: 'CANCELLED', notes: `${p.expense.notes ?? ''}\nCancelled: salary payment voided (${dto.reason.trim()})`.trim() } });
      const salary = await this.syncStatus(tx, p.salaryId);
      await tx.auditLog.create({
        data: { userId: user?.id ?? null, action: 'VOID', entity: 'StaffSalaryPayment', entityId: p.id,
          oldValue: JSON.stringify(p), newValue: JSON.stringify({ reason: dto.reason }) },
      });
      return { payment: voided, salary };
    });
  }

  /** Audit trail of payroll payments (creates, voids). */
  async audit() {
    const logs = await this.prisma.auditLog.findMany({
      where: { entity: 'StaffSalaryPayment' },
      include: { user: { select: { name: true, email: true } } },
      orderBy: { createdAt: 'desc' }, take: 300,
    });
    return logs.map((l) => ({ id: l.id, at: l.createdAt, action: l.action, by: l.user?.name ?? l.user?.email ?? null,
      entityId: l.entityId, old: l.oldValue ? JSON.parse(l.oldValue) : null, new: l.newValue ? JSON.parse(l.newValue) : null }));
  }

  private async nextVoucherNo() {
    // Same format as ExpensesService (max+1, so deletes never collide).
    const existing = await this.prisma.expense.findMany({ select: { voucherNo: true } });
    let max = 0;
    for (const { voucherNo } of existing) {
      const n = parseInt(voucherNo.split('/').pop() ?? '', 10);
      if (!isNaN(n) && n > max) max = n;
    }
    return `EXP/${new Date().getFullYear()}/${String(max + 1).padStart(6, '0')}`;
  }
}


