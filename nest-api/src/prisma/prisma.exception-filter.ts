import {
  ExceptionFilter,
  Catch,
  ArgumentsHost,
  NotFoundException,
  ConflictException,
  InternalServerErrorException,
} from '@nestjs/common';
import { Response } from 'express';
import { Prisma } from '../generated/client';

@Catch(Prisma.PrismaClientKnownRequestError)
export class PrismaExceptionFilter implements ExceptionFilter {
  catch(exception: Prisma.PrismaClientKnownRequestError, host: ArgumentsHost) {
    const ctx = host.switchToHttp();
    const response = ctx.getResponse<Response>();

    switch (exception.code) {
      case 'P2025':
        response.status(404).json({
          statusCode: 404,
          message: 'Record not found',
          error: 'Not Found',
        });
        break;
      case 'P2002':
        response.status(409).json({
          statusCode: 409,
          message: 'Unique constraint violation',
          error: 'Conflict',
        });
        break;
      default:
        response.status(500).json({
          statusCode: 500,
          message: 'Database error',
          error: 'Internal Server Error',
        });
        break;
    }
  }
}
