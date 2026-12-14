import { Module } from '@nestjs/common';
import { BankAccountsController, FundTransfersController } from './fund-transfers.controller';
import { FundTransfersService } from './fund-transfers.service';
import { ModuleAccessGuard } from '../common/guards/module-access.guard';

@Module({
  controllers: [FundTransfersController, BankAccountsController],
  providers: [FundTransfersService, ModuleAccessGuard],
})
export class FundTransfersModule {}
