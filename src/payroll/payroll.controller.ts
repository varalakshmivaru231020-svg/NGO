import { Body, Controller, Get, Param, Post, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiOperation, ApiTags } from '@nestjs/swagger';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import { ModuleAccessGuard } from '../common/guards/module-access.guard';
import { RequiresModule } from '../common/decorators/requires-module.decorator';
import { CurrentUser } from '../common/decorators/current-user.decorator';
import type { SessionUser } from '../approvals/approvals.service';
import { PayrollService } from './payroll.service';
import { PaymentHistoryQueryDto, PayrollQueryDto, RecordSalaryPaymentDto, VoidPaymentDto } from './dto/payroll.dto';

// Salaries are sensitive: the API itself checks the member's role grants
// "payroll" (admins always pass). Non-admin writes still go through the
// approval queue like every other mutation.
@ApiTags('payroll')
@ApiBearerAuth('JWT')
@UseGuards(JwtAuthGuard, ModuleAccessGuard)
@RequiresModule('payroll')
@Controller('payroll')
export class PayrollController {
  constructor(private svc: PayrollService) {}

  @Get() @ApiOperation({ summary: 'Monthly payroll: summary cards + one row per staff member' })
  month(@Query() q: PayrollQueryDto) { return this.svc.month(q); }

  @Get('pending') @ApiOperation({ summary: 'Every salary month (any month) with a balance still owed' })
  pending() { return this.svc.pending(); }

  @Get('payments') @ApiOperation({ summary: 'Salary payment history' })
  payments(@Query() q: PaymentHistoryQueryDto) { return this.svc.payments(q); }

  @Get('audit') @ApiOperation({ summary: 'Audit trail of payment entries and corrections' })
  audit() { return this.svc.audit(); }

  @Post('payments') @ApiOperation({ summary: 'Record a (full or part) salary payment; status updates automatically' })
  record(@Body() dto: RecordSalaryPaymentDto, @CurrentUser() user: SessionUser) { return this.svc.recordPayment(dto, user); }

  @Post('payments/:id/void') @ApiOperation({ summary: 'Void a wrong payment (kept in history)' })
  void(@Param('id') id: string, @Body() dto: VoidPaymentDto, @CurrentUser() user: SessionUser) { return this.svc.voidPayment(id, dto, user); }

  @Post('payments/:id/post-expense') @ApiOperation({ summary: 'Post an earlier payment to Expenses (once only)' })
  postExpense(@Param('id') id: string, @Body() body: { fundTransferId?: string }, @CurrentUser() user: SessionUser) {
    return this.svc.postExpense(id, body?.fundTransferId, user);
  }
}
