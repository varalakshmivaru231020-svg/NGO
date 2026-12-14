import { Body, Controller, Get, Param, Post, Put, Query, UseGuards } from '@nestjs/common';
import { ApiBearerAuth, ApiOperation, ApiTags } from '@nestjs/swagger';
import { JwtAuthGuard } from '../auth/guards/jwt-auth.guard';
import { ModuleAccessGuard } from '../common/guards/module-access.guard';
import { RequiresModule } from '../common/decorators/requires-module.decorator';
import { CurrentUser } from '../common/decorators/current-user.decorator';
import type { SessionUser } from '../approvals/approvals.service';
import { FundTransfersService } from './fund-transfers.service';
import {
  CreateBankAccountDto, CreateFundTransferDto, FundTransferQueryDto, ReclassifyExpenseDto,
  UpdateBankAccountDto, UpdateFundTransferDto,
} from './dto/fund-transfer.dto';

@ApiTags('fund-transfers')
@ApiBearerAuth('JWT')
@UseGuards(JwtAuthGuard, ModuleAccessGuard)
@RequiresModule('fund_transfers')
@Controller('fund-transfers')
export class FundTransfersController {
  constructor(private svc: FundTransfersService) {}

  @Get('summary') @ApiOperation({ summary: 'Summary cards + bank balances (same filters as list)' })
  summary(@Query() q: FundTransferQueryDto) { return this.svc.summary(q); }

  @Get('utilization') @ApiOperation({ summary: 'Fund Utilization Report' })
  utilization(@Query() q: FundTransferQueryDto) { return this.svc.utilization(q); }

  @Post('reclassify-expense/:expenseId') @ApiOperation({ summary: 'Turn a wrongly-recorded expense into an internal transfer (expense kept as RECLASSIFIED)' })
  reclassify(@Param('expenseId') id: string, @Body() dto: ReclassifyExpenseDto, @CurrentUser() u: SessionUser) {
    return this.svc.reclassifyExpense(id, dto, u);
  }

  @Get() @ApiOperation({ summary: 'List transfers' })
  findAll(@Query() q: FundTransferQueryDto) { return this.svc.findAll(q); }

  @Post() @ApiOperation({ summary: 'Record a transfer' })
  create(@Body() dto: CreateFundTransferDto, @CurrentUser() u: SessionUser) { return this.svc.create(dto, u); }

  @Get(':id/document') document(@Param('id') id: string) { return this.svc.document(id); }
  @Get(':id/history') history(@Param('id') id: string) { return this.svc.history(id); }

  @Post(':id/cancel') @ApiOperation({ summary: 'Cancel (kept in history)' })
  cancel(@Param('id') id: string, @CurrentUser() u: SessionUser) { return this.svc.cancel(id, u); }

  @Get(':id') findOne(@Param('id') id: string) { return this.svc.findOne(id); }

  @Put(':id') update(@Param('id') id: string, @Body() dto: UpdateFundTransferDto, @CurrentUser() u: SessionUser) {
    return this.svc.update(id, dto, u);
  }
}

// Bank accounts are read by the Expenses and Payroll forms too, so listing
// needs only a login; changing them is admin-only via module access.
@ApiTags('bank-accounts')
@ApiBearerAuth('JWT')
@UseGuards(JwtAuthGuard)
@Controller('bank-accounts')
export class BankAccountsController {
  constructor(private svc: FundTransfersService) {}

  @Get() list(@Query('all') all?: string) { return this.svc.accounts(all === 'true'); }

  @Get('open-transfers') @ApiOperation({ summary: 'Completed transfers with money left (for expense "link to transfer" picker)' })
  open() { return this.svc.open(); }

  @Post() @UseGuards(ModuleAccessGuard) @RequiresModule('fund_transfers')
  create(@Body() dto: CreateBankAccountDto) { return this.svc.createAccount(dto); }

  @Put(':id') @UseGuards(ModuleAccessGuard) @RequiresModule('fund_transfers')
  update(@Param('id') id: string, @Body() dto: UpdateBankAccountDto) { return this.svc.updateAccount(id, dto); }
}
