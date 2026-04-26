import { Test, TestingModule } from '@nestjs/testing';
import { NotFoundException } from '@nestjs/common';
import { TodosService } from './todos.service';
import { PrismaService } from '../prisma/prisma.service';

describe('TodosService', () => {
  let service: TodosService;
  let prisma: {
    todo: {
      findMany: jest.Mock;
      create: jest.Mock;
      findFirst: jest.Mock;
      update: jest.Mock;
      delete: jest.Mock;
    };
  };

  beforeEach(async () => {
    prisma = {
      todo: {
        findMany: jest.fn(),
        create: jest.fn(),
        findFirst: jest.fn(),
        update: jest.fn(),
        delete: jest.fn(),
      },
    };

    const module: TestingModule = await Test.createTestingModule({
      providers: [
        TodosService,
        { provide: PrismaService, useValue: prisma },
      ],
    }).compile();

    service = module.get<TodosService>(TodosService);
  });

  it('should be defined', () => {
    expect(service).toBeDefined();
  });

  describe('findAll', () => {
    it('should return todos for a specific user', async () => {
      const mockTodos = [
        { id: '1', title: 'Test', completed: false, userId: 'user1' },
      ];
      prisma.todo.findMany.mockResolvedValue(mockTodos);

      const result = await service.findAll('user1');

      expect(prisma.todo.findMany).toHaveBeenCalledWith({
        where: { userId: 'user1' },
        orderBy: { createdAt: 'desc' },
      });
      expect(result).toEqual(mockTodos);
    });
  });

  describe('create', () => {
    it('should create a todo for a user', async () => {
      const mockTodo = {
        id: '1',
        title: 'Test',
        completed: false,
        userId: 'user1',
      };
      prisma.todo.create.mockResolvedValue(mockTodo);

      const result = await service.create('user1', { title: 'Test' });

      expect(prisma.todo.create).toHaveBeenCalledWith({
        data: { title: 'Test', userId: 'user1' },
      });
      expect(result).toEqual(mockTodo);
    });
  });

  describe('findOne', () => {
    it('should return a todo if it belongs to the user', async () => {
      const mockTodo = {
        id: 'id-1',
        title: 'Test',
        completed: false,
        userId: 'user1',
      };
      prisma.todo.findFirst.mockResolvedValue(mockTodo);

      const result = await service.findOne('user1', 'id-1');

      expect(prisma.todo.findFirst).toHaveBeenCalledWith({
        where: { id: 'id-1', userId: 'user1' },
      });
      expect(result).toEqual(mockTodo);
    });

    it('should throw NotFoundException if todo does not exist', async () => {
      prisma.todo.findFirst.mockResolvedValue(null);

      await expect(service.findOne('user1', 'nonexistent')).rejects.toThrow(
        NotFoundException,
      );
    });

    it('should throw NotFoundException for cross-user access', async () => {
      prisma.todo.findFirst.mockResolvedValue(null);

      await expect(
        service.findOne('user2', 'user1-todo-id'),
      ).rejects.toThrow(NotFoundException);
    });
  });

  describe('update', () => {
    it('should find first then update a todo', async () => {
      const existing = {
        id: 'id-1',
        title: 'Old',
        completed: false,
        userId: 'user1',
      };
      const updated = { ...existing, title: 'Updated' };
      prisma.todo.findFirst.mockResolvedValue(existing);
      prisma.todo.update.mockResolvedValue(updated);

      const result = await service.update('user1', 'id-1', {
        title: 'Updated',
      });

      expect(prisma.todo.findFirst).toHaveBeenCalledWith({
        where: { id: 'id-1', userId: 'user1' },
      });
      expect(prisma.todo.update).toHaveBeenCalledWith({
        where: { id: 'id-1' },
        data: { title: 'Updated' },
      });
      expect(result).toEqual(updated);
    });
  });

  describe('remove', () => {
    it('should find first then delete a todo', async () => {
      const existing = {
        id: 'id-1',
        title: 'Test',
        completed: false,
        userId: 'user1',
      };
      prisma.todo.findFirst.mockResolvedValue(existing);
      prisma.todo.delete.mockResolvedValue(undefined);

      await service.remove('user1', 'id-1');

      expect(prisma.todo.findFirst).toHaveBeenCalledWith({
        where: { id: 'id-1', userId: 'user1' },
      });
      expect(prisma.todo.delete).toHaveBeenCalledWith({
        where: { id: 'id-1' },
      });
    });
  });
});
