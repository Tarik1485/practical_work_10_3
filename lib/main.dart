import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

void main() {
  if (kIsWeb) {
    databaseFactory = databaseFactoryFfiWeb;
  }
  runApp(const MigrationApp());
}

class MigrationHelper {
  MigrationHelper._();
  static final MigrationHelper instance = MigrationHelper._();

  static const int currentVersion = 4;
  Database? _database;

  final List<String> logs = [];

  void log(String message) {
    final line = '${DateTime.now().toIso8601String()}  $message';
    logs.insert(0, line);
    debugPrint(line);
  }

  Future<Database> get database async {
    if (_database != null && _database!.isOpen) return _database!;

    _database = await openDatabase(
      p.join(await getDatabasesPath(), 'migration_app.db'),
      version: currentVersion,
      onCreate: _createDatabase,
      onUpgrade: _upgradeDatabase,
      onDowngrade: (db, oldVersion, newVersion) async {
        throw Exception('Downgrade is not supported');
      },
    );
    return _database!;
  }

  Future<void> _createDatabase(Database db, int version) async {
    log('Creating new database, version $version');

    await db.execute('''
      CREATE TABLE users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        email TEXT NOT NULL
      )
    ''');

    await db.execute('ALTER TABLE users ADD COLUMN phone TEXT');

    await db.execute('''
      CREATE TABLE preferences (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        userId INTEGER NOT NULL,
        theme TEXT NOT NULL DEFAULT 'light',
        language TEXT NOT NULL DEFAULT 'uk',
        FOREIGN KEY (userId) REFERENCES users(id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX idx_users_email ON users(email)',
    );
    await db.execute(
      'CREATE INDEX idx_pref_user ON preferences(userId)',
    );

    log('Database created successfully at version 4');
  }

  Future<void> _upgradeDatabase(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    log('Migration started: $oldVersion -> $newVersion');

    if (oldVersion < 2) {
      log('Migration 1 -> 2: adding phone column');
      await db.execute('ALTER TABLE users ADD COLUMN phone TEXT');
    }

    if (oldVersion < 3) {
      log('Migration 2 -> 3: creating preferences table');
      await db.execute('''
        CREATE TABLE preferences (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          userId INTEGER NOT NULL,
          theme TEXT NOT NULL DEFAULT 'light',
          language TEXT NOT NULL DEFAULT 'uk',
          FOREIGN KEY (userId) REFERENCES users(id) ON DELETE CASCADE
        )
      ''');

      await db.execute('''
        INSERT INTO preferences (userId, theme, language)
        SELECT id, 'light', 'uk' FROM users
      ''');
    }

    if (oldVersion < 4) {
      log('Migration 3 -> 4: creating indexes');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_users_email ON users(email)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_pref_user ON preferences(userId)',
      );
    }

    await _verifyIntegrity(db);
    log('Migration completed successfully');
  }

  Future<void> _verifyIntegrity(Database db) async {
    final result = await db.rawQuery('PRAGMA integrity_check');
    final status = result.first.values.first.toString();

    if (status != 'ok') {
      throw Exception('Database integrity check failed: $status');
    }

    log('Integrity check: OK');
  }

  Future<int> getVersion() async {
    return (await database).getVersion();
  }

  Future<List<Map<String, dynamic>>> getUsers() async {
    return (await database).query('users');
  }

  Future<List<Map<String, dynamic>>> getTableInfo(String table) async {
    return (await database).rawQuery('PRAGMA table_info($table)');
  }

  Future<List<Map<String, dynamic>>> getIndexes(String table) async {
    return (await database).rawQuery('PRAGMA index_list($table)');
  }

  Future<List<Map<String, dynamic>>> getPreferences() async {
    return (await database).query('preferences');
  }

  Future<String> exportSchema() async {
    final db = await database;
    final tables = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
    );
    final indexes = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='index' AND name NOT LIKE 'sqlite_%'",
    );

    final result = StringBuffer();
    result.writeln('-- Database version: $currentVersion');
    result.writeln('-- Tables');

    for (final item in tables) {
      result.writeln('${item['sql']};');
    }

    result.writeln('-- Indexes');

    for (final item in indexes) {
      if (item['sql'] != null) {
        result.writeln('${item['sql']};');
      }
    }

    return result.toString();
  }

  Future<void> runMigrationTest() async {
    final path = p.join(await getDatabasesPath(), 'migration_test.db');

    log('========== MIGRATION TEST ==========');

    await deleteDatabase(path);

    var testDb = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            email TEXT NOT NULL
          )
        ''');

        await db.insert('users', {
          'name': 'Test User',
          'email': 'test@example.com',
        });
      },
    );

    log('Test database version 1 created');
    await testDb.close();

    testDb = await openDatabase(
      path,
      version: currentVersion,
      onUpgrade: _upgradeDatabase,
    );

    log('Test database upgraded to version 4');

    final version = await testDb.getVersion();
    if (version != 4) throw Exception('Incorrect database version');

    final users = await testDb.query('users');
    if (users.isEmpty || users.first['name'] != 'Test User') {
      throw Exception('User data was not preserved');
    }
    log('User data preservation: PASSED');

    final columns = await testDb.rawQuery('PRAGMA table_info(users)');
    if (!columns.any((column) => column['name'] == 'phone')) {
      throw Exception('Phone column was not created');
    }
    log('Phone column: PASSED');

    final preferences = await testDb.query('preferences');
    if (preferences.isEmpty) {
      throw Exception('Default preferences were not created');
    }
    log('Preferences table and default data: PASSED');

    final indexes = await testDb.rawQuery('PRAGMA index_list(users)');
    if (!indexes.any((index) => index['name'] == 'idx_users_email')) {
      throw Exception('Email index was not created');
    }
    log('Email index: PASSED');

    await _verifyIntegrity(testDb);

    // Перевірка rollback: невдала транзакція не повинна зберегти зміни.
    try {
      await testDb.transaction((txn) async {
        await txn.insert('users', {
          'name': 'Rollback User',
          'email': 'rollback@example.com',
        });
        throw Exception('Intentional rollback test');
      });
    } catch (_) {
      log('Intentional transaction error caught');
    }

    final rollbackUsers = await testDb.query(
      'users',
      where: 'email = ?',
      whereArgs: ['rollback@example.com'],
    );

    if (rollbackUsers.isNotEmpty) {
      throw Exception('Rollback test failed');
    }

    log('Transaction rollback: PASSED');

    await testDb.close();
    await deleteDatabase(path);

    log('ALL MIGRATION TESTS PASSED');
  }

  Future<void> addDemoUser() async {
    final db = await database;
    await db.insert('users', {
      'name': 'Новий користувач',
      'email': 'user${DateTime.now().millisecondsSinceEpoch}@example.com',
      'phone': '+380000000000',
    });
    log('Demo user added');
  }
}

class MigrationApp extends StatelessWidget {
  const MigrationApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SQLite Migrations',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const MigrationScreen(),
    );
  }
}

class MigrationScreen extends StatefulWidget {
  const MigrationScreen({super.key});

  @override
  State<MigrationScreen> createState() => _MigrationScreenState();
}

class _MigrationScreenState extends State<MigrationScreen> {
  final helper = MigrationHelper.instance;

  int? version;
  List<Map<String, dynamic>> users = [];
  List<Map<String, dynamic>> columns = [];
  List<Map<String, dynamic>> indexes = [];
  List<Map<String, dynamic>> preferences = [];
  String schema = '';
  bool loading = true;
  bool testing = false;
  String status = 'Завантаження бази даних...';

  @override
  void initState() {
    super.initState();
    refreshData();
  }

  Future<void> refreshData() async {
    setState(() => loading = true);

    try {
      final v = await helper.getVersion();
      final u = await helper.getUsers();
      final c = await helper.getTableInfo('users');
      final i = await helper.getIndexes('users');
      final p = await helper.getPreferences();
      final s = await helper.exportSchema();

      if (!mounted) return;

      setState(() {
        version = v;
        users = u;
        columns = c;
        indexes = i;
        preferences = p;
        schema = s;
        loading = false;
        status = 'База даних готова';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        status = 'Помилка: $e';
      });
    }
  }

  Future<void> runTest() async {
    setState(() {
      testing = true;
      status = 'Виконується тест міграції...';
    });

    try {
      await helper.runMigrationTest();
      if (!mounted) return;
      setState(() => status = 'Усі тести міграції успішно пройдені!');
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Міграція та перевірки успішні!')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => status = 'Помилка тесту: $e');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Помилка: $e')),
      );
    } finally {
      if (mounted) setState(() => testing = false);
      await refreshData();
    }
  }

  Future<void> addUser() async {
    try {
      await helper.addDemoUser();
      await refreshData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Помилка: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('SQLite Migration Manager'),
        actions: [
          IconButton(
            onPressed: refreshData,
            icon: const Icon(Icons.refresh),
            tooltip: 'Оновити',
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: refreshData,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.storage, size: 36),
                      title: const Text('Версія бази даних'),
                      subtitle: Text('Поточна версія: ${version ?? '-'} / 4'),
                      trailing: const Chip(label: Text('SQLite')),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Схема міграцій',
                            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 12),
                          const ListTile(
                            leading: CircleAvatar(child: Text('1')),
                            title: Text('Початкова таблиця users'),
                            subtitle: Text('id, name, email'),
                          ),
                          const ListTile(
                            leading: CircleAvatar(child: Text('2')),
                            title: Text('Додавання телефону'),
                            subtitle: Text('ALTER TABLE users ADD COLUMN phone'),
                          ),
                          const ListTile(
                            leading: CircleAvatar(child: Text('3')),
                            title: Text('Таблиця preferences'),
                            subtitle: Text('Тема та мова користувача'),
                          ),
                          const ListTile(
                            leading: CircleAvatar(child: Text('4')),
                            title: Text('Індекси'),
                            subtitle: Text('idx_users_email, idx_pref_user'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Text(status, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: testing ? null : runTest,
                              icon: testing
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.play_arrow),
                              label: Text(testing ? 'Тестування...' : 'Запустити тест міграції'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: addUser,
                              icon: const Icon(Icons.person_add),
                              label: const Text('Додати тестового користувача'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _section('Користувачі (${users.length})'),
                  ...users.map((user) => Card(
                        child: ListTile(
                          leading: const Icon(Icons.person),
                          title: Text(user['name'].toString()),
                          subtitle: Text(
                            '${user['email']}\\nТелефон: ${user['phone'] ?? 'Не вказано'}',
                          ),
                          isThreeLine: true,
                        ),
                      )),
                  const SizedBox(height: 12),
                  _section('Структура таблиці users'),
                  ...columns.map((column) => Card(
                        child: ListTile(
                          title: Text(column['name'].toString()),
                          subtitle: Text(
                            'Тип: ${column['type']} | NOT NULL: ${column['notnull']}',
                          ),
                          trailing: column['pk'] == 1
                              ? const Chip(label: Text('PRIMARY KEY'))
                              : null,
                        ),
                      )),
                  const SizedBox(height: 12),
                  _section('Індекси users'),
                  ...indexes.map((index) => Card(
                        child: ListTile(
                          leading: const Icon(Icons.speed),
                          title: Text(index['name'].toString()),
                          subtitle: Text('Unique: ${index['unique']}'),
                        ),
                      )),
                  const SizedBox(height: 12),
                  _section('Налаштування користувачів (${preferences.length})'),
                  ...preferences.map((pref) => Card(
                        child: ListTile(
                          leading: const Icon(Icons.settings),
                          title: Text('User ID: ${pref['userId']}'),
                          subtitle: Text(
                            'Тема: ${pref['theme']} | Мова: ${pref['language']}',
                          ),
                        ),
                      )),
                  const SizedBox(height: 12),
                  _section('Експорт схеми SQL'),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(
                        schema,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _section('Логи процесу міграції'),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: helper.logs.isEmpty
                            ? [const Text('Логи поки відсутні')]
                            : helper.logs
                                .map((line) => Padding(
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Text(
                                        line,
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                        ),
                                      ),
                                    ))
                                .toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _section(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 8),
      child: Text(
        title,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
    );
  }
}

