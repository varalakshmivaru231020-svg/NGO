import { IsString, IsInt, IsOptional, IsDateString, IsBoolean, Matches, Min, IsIn, IsNotEmpty } from 'class-validator';
import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';

export const PAYROLL_STATUSES = ['PAID', 'PARTIAL', 'UNPAID'] as const;

export class PayrollQueryDto {
  @ApiProperty({ example: '2026-12' }) @Matches(/^\d{4}-(0[1-9]|1[0-2])$/) month: string;
  @ApiPropertyOptional() @IsOptional() @IsString() search?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() designation?: string;
  @ApiPropertyOptional({ enum: PAYROLL_STATUSES }) @IsOptional() @IsIn(PAYROLL_STATUSES) status?: string;
}

export class PaymentHistoryQueryDto {
  @ApiPropertyOptional() @IsOptional() @IsDateString() from?: string;
  @ApiPropertyOptional() @IsOptional() @IsDateString() to?: string;
  @ApiPropertyOptional() @IsOptional() @Matches(/^\d{4}-(0[1-9]|1[0-2])$/) month?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() staffId?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() search?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() designation?: string;
  @ApiPropertyOptional({ description: 'true = include voided entries' }) @IsOptional() @IsString() includeVoided?: string;
}

export class RecordSalaryPaymentDto {
  @ApiProperty() @IsString() staffId: string;
  @ApiProperty({ example: '2026-12' }) @Matches(/^\d{4}-(0[1-9]|1[0-2])$/, { message: 'month must be YYYY-MM' }) month: string;
  @ApiProperty() @IsInt() @Min(1) amount: number;
  @ApiPropertyOptional() @IsOptional() @IsDateString() paidOn?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() paymentMode?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() reference?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() bankAccountId?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() notes?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() enteredBy?: string;
  @ApiPropertyOptional({ description: 'Also post this payment as a Staff Salary expense (once only)' })
  @IsOptional() @IsBoolean() postAsExpense?: boolean;
  @ApiPropertyOptional({ description: 'Fund transfer whose money paid this salary' })
  @IsOptional() @IsString() fundTransferId?: string;
}

export class VoidPaymentDto {
  @ApiProperty() @IsString() @IsNotEmpty() reason: string;
}
