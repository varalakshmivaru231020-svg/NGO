import { Module } from '@nestjs/common';
import { PayrollController } from './payroll.controller';
import { PayrollService } from './payroll.service';
import { ModuleAccessGuard } from '../common/guards/module-access.guard';

@Module({ controllers: [PayrollController], providers: [PayrollService, ModuleAccessGuard] })
export class PayrollModule {}
