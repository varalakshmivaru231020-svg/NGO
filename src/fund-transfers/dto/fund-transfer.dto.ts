import { IsString, IsInt, IsIn, IsOptional, IsDateString, Min, IsNotEmpty, IsBoolean, MaxLength } from 'class-validator';
import { ApiProperty, ApiPropertyOptional, PartialType } from '@nestjs/swagger';
import { PaginationDto } from '../../common/dto/pagination.dto';

export const TRANSFER_STATUSES = ['PENDING', 'COMPLETED', 'FAILED', 'CANCELLED'] as const;
export const ACCOUNT_TYPES = ['CURRENT', 'SAVINGS', 'OTHER'] as const;

export class CreateBankAccountDto {
  @ApiProperty() @IsString() @IsNotEmpty() @MaxLength(80) name: string;
  @ApiPropertyOptional({ enum: ACCOUNT_TYPES }) @IsOptional() @IsIn(ACCOUNT_TYPES) type?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() bankName?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() accountNumber?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() ifscCode?: string;
  @ApiPropertyOptional() @IsOptional() @IsInt() openingBalance?: number;
  @ApiPropertyOptional() @IsOptional() @IsInt() adjustments?: number;
  @ApiPropertyOptional() @IsOptional() @IsBoolean() isActive?: boolean;
}
export class UpdateBankAccountDto extends PartialType(CreateBankAccountDto) {}

export class CreateFundTransferDto {
  @ApiPropertyOptional() @IsOptional() @IsDateString() date?: string;
  @ApiProperty() @IsString() fromAccountId: string;
  @ApiProperty() @IsString() toAccountId: string;
  @ApiProperty() @IsInt() @Min(1) amount: number;
  @ApiPropertyOptional() @IsOptional() @IsString() fundCategory?: string;
  @ApiProperty() @IsString() @IsNotEmpty() purpose: string;
  @ApiPropertyOptional({ example: 'NEFT' }) @IsOptional() @IsString() paymentMode?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() utr?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() remarks?: string;
  @ApiPropertyOptional({ description: 'base64 data URL' }) @IsOptional() @IsString() document?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() documentName?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() enteredBy?: string;
  @ApiPropertyOptional({ enum: TRANSFER_STATUSES }) @IsOptional() @IsIn(TRANSFER_STATUSES) status?: string;
}
export class UpdateFundTransferDto extends PartialType(CreateFundTransferDto) {}

export class FundTransferQueryDto extends PaginationDto {
  @ApiPropertyOptional() @IsOptional() @IsDateString() from?: string;
  @ApiPropertyOptional() @IsOptional() @IsDateString() to?: string;
  @ApiPropertyOptional({ description: 'either side of the transfer' }) @IsOptional() @IsString() accountId?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() fundCategory?: string;
  @ApiPropertyOptional({ enum: TRANSFER_STATUSES }) @IsOptional() @IsIn(TRANSFER_STATUSES) status?: string;
}

export class ReclassifyExpenseDto {
  @ApiProperty() @IsString() fromAccountId: string;
  @ApiProperty() @IsString() toAccountId: string;
  @ApiPropertyOptional() @IsOptional() @IsString() utr?: string;
  @ApiPropertyOptional() @IsOptional() @IsString() reason?: string;
}
