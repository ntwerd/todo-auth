import {
  Controller,
  Get,
  Post,
  Put,
  Delete,
  Body,
  Param,
  Headers,
  HttpCode,
  UseFilters,
} from '@nestjs/common';
import { TodosService } from './todos.service';
import { CreateTodoDto, UpdateTodoDto } from './dto';
import { PrismaExceptionFilter } from '../prisma/prisma.exception-filter';

@Controller('todos')
@UseFilters(PrismaExceptionFilter)
export class TodosController {
  constructor(private readonly todoService: TodosService) {}

  @Get()
  findAll(@Headers('x-authenticated-user') userId: string) {
    return this.todoService.findAll(userId ?? '');
  }

  @Post()
  @HttpCode(201)
  create(
    @Headers('x-authenticated-user') userId: string,
    @Body() createTodoDto: CreateTodoDto,
  ) {
    return this.todoService.create(userId ?? '', createTodoDto);
  }

  @Put(':id')
  update(
    @Headers('x-authenticated-user') userId: string,
    @Param('id') id: string,
    @Body() updateTodoDto: UpdateTodoDto,
  ) {
    return this.todoService.update(userId ?? '', id, updateTodoDto);
  }

  @Delete(':id')
  @HttpCode(204)
  remove(
    @Headers('x-authenticated-user') userId: string,
    @Param('id') id: string,
  ) {
    return this.todoService.remove(userId ?? '', id);
  }
}
