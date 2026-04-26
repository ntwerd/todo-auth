import { Test, TestingModule } from '@nestjs/testing';
import { TodosController } from './todos.controller';
import { TodosService } from './todos.service';

describe('TodosController', () => {
  let controller: TodosController;
  let service: {
    findAll: jest.Mock;
    create: jest.Mock;
    findOne: jest.Mock;
    update: jest.Mock;
    remove: jest.Mock;
  };

  beforeEach(async () => {
    service = {
      findAll: jest.fn(),
      create: jest.fn(),
      findOne: jest.fn(),
      update: jest.fn(),
      remove: jest.fn(),
    };

    const module: TestingModule = await Test.createTestingModule({
      controllers: [TodosController],
      providers: [{ provide: TodosService, useValue: service }],
    }).compile();

    controller = module.get<TodosController>(TodosController);
  });

  it('should be defined', () => {
    expect(controller).toBeDefined();
  });

  describe('GET /todos', () => {
    it('should return all todos for authenticated user', async () => {
      const mockTodos = [
        { id: '1', title: 'Test', completed: false, userId: 'user1' },
      ];
      service.findAll.mockResolvedValue(mockTodos);

      const result = await controller.findAll('user1');

      expect(service.findAll).toHaveBeenCalledWith('user1');
      expect(result).toEqual(mockTodos);
    });

    it('should use empty string when no X-Authenticated-User header', async () => {
      service.findAll.mockResolvedValue([]);

      const result = await controller.findAll(undefined as unknown as string);

      expect(service.findAll).toHaveBeenCalledWith('');
      expect(result).toEqual([]);
    });
  });

  describe('POST /todos', () => {
    it('should create a todo for authenticated user', async () => {
      const mockTodo = {
        id: '1',
        title: 'New',
        completed: false,
        userId: 'user1',
      };
      service.create.mockResolvedValue(mockTodo);

      const result = await controller.create('user1', { title: 'New' });

      expect(service.create).toHaveBeenCalledWith('user1', { title: 'New' });
      expect(result).toEqual(mockTodo);
    });
  });

  describe('PUT /todos/:id', () => {
    it('should update a todo for authenticated user', async () => {
      const mockTodo = {
        id: 'id-1',
        title: 'Updated',
        completed: false,
        userId: 'user1',
      };
      service.update.mockResolvedValue(mockTodo);

      const result = await controller.update('user1', 'id-1', {
        title: 'Updated',
      });

      expect(service.update).toHaveBeenCalledWith('user1', 'id-1', {
        title: 'Updated',
      });
      expect(result).toEqual(mockTodo);
    });
  });

  describe('DELETE /todos/:id', () => {
    it('should delete a todo for authenticated user', async () => {
      service.remove.mockResolvedValue(undefined);

      await controller.remove('user1', 'id-1');

      expect(service.remove).toHaveBeenCalledWith('user1', 'id-1');
    });
  });
});
