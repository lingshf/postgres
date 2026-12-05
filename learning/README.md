# PostgreSQL 源码学习指南（lingshf/postgres · `learning` 分支）

> 目标：让一个 Linux 新手能在 WSL Ubuntu 里**看懂 PostgreSQL 是什么、怎么用、代码怎么组织、怎么改、怎么编译、怎么对比改动前后的效果、怎么调试**。
> 命令、文件名、函数名保持英文，说明用中文。

本目录文件：

| 文件 | 作用 |
|---|---|
| `learning/README.md` | 本文档（总入口） |
| `learning/demo.sh` | 一键脚本：编译"原版"和"修改版"两个 PostgreSQL，分别启动，在两边执行同一条 SQL 做对比 |
| `learning/sample.diff` | 样例功能（`learning_hello`）相对上游的完整代码改动，方便直接阅读 |

---

## 0. 验证状态（重要）

在 WSL Ubuntu 24.04（20 核）中，从 GitHub **全新 clone `learning` 分支**后实际执行过的步骤（2026-12-04）：

| 步骤 | 状态 | 说明 |
|---|---|---|
| `git clone -b learning` 到 `~/`（非 `/mnt/c`），`demo.sh` 为 LF 换行且可执行 | ✅ 已验证 | |
| `bash learning/demo.sh check` 能正确报告缺失工具 | ✅ 已验证 | 输出 `MISSING required tools: bison flex` |
| `src/include/catalog/duplicate_oids`（检查新 OID 9876 不冲突） | ✅ 已验证 | 无输出 = 无冲突 |
| 不装 bison 直接 `./configure` | ✅ 已验证会失败 | `configure: error: bison not found`（预期行为） |
| `./configure --without-icu --without-readline`（临时用只打印版本号的假 bison/flex 绕过检查） | ✅ 已验证 | 仅用于下面两步的局部验证，验证后已删除该目录 |
| `make -C src/backend/utils fmgr-stamp`（perl 生成 fmgr 表） | ✅ 已验证 | `fmgroids.h` 出现 `#define F_LEARNING_HELLO 9876`，`fmgrtab.c` 出现 `{ 9876, 1, true, false, "learning_hello", learning_hello }` |
| 编译 `src/backend/utils/adt/misc.o`、`src/backend/utils/fmgrtab.o` | ✅ 已验证 | gcc 无警告无错误，`nm misc.o` 有 `T learning_hello` |
| 完整 `make` / `make install` / `initdb` / 启动 / `psql` | ⏳ **待用户验证** | 需要先安装 `bison`、`flex`（git 源码里的 SQL 语法分析器 `gram.y` 必须用 bison 生成） |
| `bash learning/demo.sh all` 原版 vs 修改版对比 | ⏳ **待用户验证** | 同上 |
| `make check`（回归测试，含新增的 `misc_functions` 用例） | ⏳ **待用户验证** | 同上 |
| gdb 调试 | ⏳ **待用户验证** | 需要安装 `gdb` |

需要用户执行一次（需要 sudo 密码）：

```bash
sudo apt update
sudo apt install -y build-essential bison flex pkg-config libreadline-dev zlib1g-dev gdb git
```

> 当前 WSL 里已有：`gcc`、`make`、`perl`、`git`、`python3`、`zlib1g-dev`。
> 缺少：`bison`、`flex`（**必须**）、`libreadline-dev`（推荐，psql 方向键/历史记录）、`pkg-config`（推荐）、`gdb`（调试用）。
> 本指南默认 `--without-icu`，所以**不需要** `libicu-dev`。想要 ICU 排序规则时再装 `libicu-dev` 并去掉 `--without-icu`。

---

## 1. PostgreSQL 是什么？核心概念

PostgreSQL（简称 PG）是一个开源的**关系型数据库管理系统**。你用 SQL 告诉它"存什么、查什么"，它负责把数据安全地存到磁盘、并发地给很多客户端用、崩溃后能恢复。

| 概念 | 一句话解释 |
|---|---|
| 集群（cluster）/ 数据目录 | `initdb` 创建的一个目录（例如 `~/pg-after-data`），一个 PG 服务进程管理一个数据目录，里面可以有多个数据库 |
| 数据库 / schema / 表 | 层级：数据库 → schema（默认 `public`）→ 表、视图、函数 |
| postmaster / backend | 服务主进程叫 postmaster；**每个客户端连接 fork 一个 backend 子进程**专门为它服务 |
| 系统目录（catalog） | PG 用自己的表来描述自己：`pg_class`（所有表）、`pg_proc`（所有函数）、`pg_type`（所有类型）……本指南的样例就是往 `pg_proc` 里加一行 |
| OID | 系统目录里每个对象的数字编号，例如本样例函数 OID = `9876` |
| MVCC | 多版本并发控制：更新不覆盖旧行，而是写新版本；读写互不阻塞。`VACUUM` 负责清理旧版本 |
| WAL | 预写日志（Write-Ahead Log）：先写日志再改数据文件，崩溃后靠 WAL 恢复，也用于主从复制 |
| shared buffers | 共享内存里的页缓存（8KB 一页），所有 backend 共用 |
| 执行计划 | SQL → 优化器选出最便宜的执行方式（顺序扫描？索引扫描？哈希连接？），用 `EXPLAIN` 查看 |

---

## 2. 作为"用户"怎么用 PostgreSQL

> 想先体验，不编译源码：`sudo apt install -y postgresql`，然后 `sudo -u postgres psql`。
> 下面的命令用的是**我们自己编译的版本**（第 4 节），路径为 `~/pg-after/bin`。

```bash
export PATH=$HOME/pg-after/bin:$PATH        # 让 shell 找到我们编译的 psql/pg_ctl
initdb -D ~/pgdata -U postgres              # 创建数据目录（只需一次）
pg_ctl -D ~/pgdata -l ~/pgdata/server.log start   # 启动
psql -U postgres -d postgres                # 连接（默认端口 5432）
pg_ctl -D ~/pgdata stop                     # 停止
```

`psql` 里常用命令：

```sql
\l                -- 列出数据库
\c mydb           -- 切换数据库
\dt               -- 列出表
\d tablename      -- 查看表结构
\df learning*     -- 查看函数（本样例的函数也能这样查到）
\timing on        -- 显示每条 SQL 耗时
\q                -- 退出

CREATE DATABASE mydb;
CREATE TABLE t (id int PRIMARY KEY, name text);
INSERT INTO t SELECT g, 'name' || g FROM generate_series(1, 100000) g;
SELECT count(*) FROM t WHERE id < 100;
EXPLAIN ANALYZE SELECT * FROM t WHERE id = 42;   -- 查看执行计划（应是 Index Scan）
```

---

## 3. 架构与代码地图

### 3.1 进程结构

```mermaid
flowchart LR
  C1[psql 客户端] -- TCP/Unix socket --> PM[postmaster<br/>src/backend/postmaster/postmaster.c]
  PM -- fork --> B1[backend 进程<br/>tcop/postgres.c PostgresMain]
  PM -- fork --> BG[后台进程: checkpointer / walwriter /<br/>autovacuum / bgwriter ...]
  B1 <--> SB[(shared buffers<br/>共享内存)]
  BG <--> SB
  SB <--> DISK[(数据文件 + WAL<br/>数据目录)]
```

### 3.2 重要目录

| 目录 | 内容 |
|---|---|
| `src/backend/main/main.c` | 服务端程序入口 `main()` |
| `src/backend/postmaster/` | postmaster 主进程、各后台进程 |
| `src/backend/tcop/` | "traffic cop"：`postgres.c` 是每个 backend 的主循环，收 SQL、分派执行 |
| `src/backend/parser/` | 词法 `scan.l`（flex）、语法 `gram.y`（bison）、语义分析 `analyze.c` |
| `src/backend/rewrite/` | 规则/视图重写 |
| `src/backend/optimizer/` | 优化器：生成路径、估算代价、选计划 |
| `src/backend/executor/` | 执行器：每种计划节点一个文件，如 `nodeSeqscan.c`、`nodeHashjoin.c` |
| `src/backend/access/` | 表/索引访问方法：`heap/`（堆表）、`nbtree/`（B-tree 索引）、`transam/`（事务、WAL） |
| `src/backend/storage/` | 缓冲区 `buffer/bufmgr.c`、锁 `lmgr/`、磁盘 `smgr/md.c` |
| `src/backend/utils/adt/` | **内置数据类型和函数的实现**（"abstract data types"）。本样例改的就是这里的 `misc.c` |
| `src/backend/utils/fmgr/` | 函数管理器：按 OID 找到 C 函数并调用 |
| `src/include/catalog/*.dat` | 系统目录的**初始数据**。`pg_proc.dat` 列出所有内置函数 |
| `src/bin/` | 客户端工具：`psql/`、`initdb/`、`pg_ctl/`、`pg_dump/` |
| `src/test/regress/` | 回归测试：`sql/*.sql` 是输入，`expected/*.out` 是期望输出 |
| `contrib/` | 官方扩展（`pg_stat_statements`、`hstore` 等），是学习写扩展的好例子 |

### 3.3 一条 SQL 在代码里怎么流转（建议阅读顺序）

以 `SELECT learning_hello('WSL');` 为例，按这个顺序读（可以用 `git grep -n '^函数名'` 定位定义）：

1. `src/backend/main/main.c` → `main()`，最终调用 `PostmasterMain()`
2. `src/backend/postmaster/postmaster.c` → `PostmasterMain()` → `ServerLoop()`：等待连接，fork backend
3. `src/backend/tcop/postgres.c` → `PostgresMain()`：backend 主循环，收到 `'Q'`（简单查询）消息后调用
4. `exec_simple_query()`（同文件）：下面几步全由它串起来
5. **解析**：`pg_parse_query()` → `raw_parser()`（`parser/parser.c`，内部是 bison 生成的 `gram.c`）→ 得到原始语法树
6. **语义分析**：`parse_analyze_fixedparams()`（`parser/analyze.c`）。这里会查 `pg_proc` 找名叫 `learning_hello`、参数为 `text` 的函数——**原版找不到就报 "function ... does not exist"**（报错位置：`parser/parse_func.c` 的 `ParseFuncOrColumn()`）
7. **重写**：`pg_rewrite_query()`（`rewrite/rewriteHandler.c`）
8. **优化**：`pg_plan_queries()` → `planner()` → `standard_planner()`（`optimizer/plan/planner.c`）。常量函数可能在这里被 `eval_const_expressions()`（`optimizer/util/clauses.c`）提前算出
9. **执行**：`PortalRun()`（`tcop/pquery.c`）→ `ExecutorRun()`（`executor/execMain.c`）→ 计划节点 → 表达式求值 `ExecInterpExpr()`（`executor/execExprInterp.c`）
10. **调用 C 函数**：通过 fmgr（`utils/fmgr/fmgr.c`）调用到 `learning_hello()`（`utils/adt/misc.c`）。内置函数的 OID→C 函数指针表 `fmgr_builtins[]` 是编译时由 `src/backend/utils/Gen_fmgrtab.pl` 从 `pg_proc.dat` 自动生成的
11. **返回结果**：`printtup.c`（`access/common/printtup.c`）把结果行按协议发回给 psql

读表数据的查询（如 `SELECT * FROM t`）在第 9 步还会进入 `executor/nodeSeqscan.c` → `access/heap/heapam.c` → `storage/buffer/bufmgr.c` → `storage/smgr/md.c`（真正读文件）。

---

## 4. Linux 新手：从零编译运行（WSL Ubuntu）

### 4.1 打开 WSL，进入 home 目录

在 Windows 终端执行 `wsl -d Ubuntu`，然后：

```bash
cd ~          # 一定要在 Linux 自己的家目录，例如 /home/<你的用户名>
pwd
```

> ⚠️ **不要**在 `/mnt/c/...`（Windows 磁盘）里编译：文件可能被转成 CRLF 换行导致脚本报错，而且跨文件系统 IO 很慢（编译可能慢 5~10 倍）。

### 4.2 安装依赖（需要 sudo 密码）

```bash
sudo apt update
sudo apt install -y build-essential bison flex pkg-config libreadline-dev zlib1g-dev gdb git
```

| 包 | 为什么需要 |
|---|---|
| `build-essential` | gcc、make 等编译工具 |
| `bison`、`flex` | 从 git 源码编译时生成 SQL 语法分析器（`gram.c`、`scan.c`）。**必需** |
| `libreadline-dev` | psql 的方向键、历史命令。没有就加 `--without-readline` |
| `zlib1g-dev` | 压缩（`pg_dump` 等用）。没有就加 `--without-zlib` |
| `pkg-config` | configure 查找库 |
| `gdb` | 调试器 |

### 4.3 获取代码

```bash
cd ~
git clone -b learning https://github.com/lingshf/postgres.git pg-learn
cd pg-learn
git log --oneline -3        # 能看到 "learning: add learning_hello() ..." 提交
```

### 4.4 编译、安装

```bash
./configure --prefix=$HOME/pg-after --enable-debug --without-icu
#   --prefix        安装到自己目录，不需要 sudo，不影响系统
#   --enable-debug  带调试符号，方便 gdb
#   --without-icu   不依赖 libicu-dev
#   （没装 libreadline-dev 时再加 --without-readline）
make -j$(nproc)             # 20 核大约 1~3 分钟
make install
ls ~/pg-after/bin           # 应看到 postgres psql initdb pg_ctl ...
```

成功时 `make` 最后一行类似：`All of PostgreSQL successfully made. Ready to install.`

### 4.5 初始化、启动、连接、验证

```bash
export PATH=$HOME/pg-after/bin:$PATH
initdb -D ~/pg-after-data -U postgres
pg_ctl -D ~/pg-after-data -l ~/pg-after-data/server.log -o "-p 5434" start
psql -p 5434 -U postgres -d postgres -c "SELECT version();"
psql -p 5434 -U postgres -d postgres -c "SELECT learning_hello('WSL');"
pg_ctl -D ~/pg-after-data stop
```

---

## 5. 样例功能：新增内置 SQL 函数 `learning_hello(text)`

### 5.1 改了什么（共 3 处源码 + 1 处测试）

完整 diff 见 [`learning/sample.diff`](sample.diff)，或在仓库里执行：

```bash
git show --stat HEAD~1            # 若 learning 分支上只有这两个提交
git log --oneline --grep='learning: add learning_hello'
git show <上面那个提交号>          # 查看完整改动
```

1. **C 实现** — `src/backend/utils/adt/misc.c`：

   ```c
   Datum
   learning_hello(PG_FUNCTION_ARGS)
   {
       char *name = text_to_cstring(PG_GETARG_TEXT_PP(0));   /* 取第 1 个参数，text → C 字符串 */

       PG_RETURN_TEXT_P(cstring_to_text(psprintf("Hello, %s! (from learning_hello in your modified PostgreSQL)",
                                                 name)));     /* C 字符串 → text 返回 */
   }
   ```
   - 所有 SQL 可调用的 C 函数签名都是 `Datum f(PG_FUNCTION_ARGS)`
   - `PG_GETARG_*` 取参数，`PG_RETURN_*` 返回值
   - `psprintf` 在当前内存上下文（memory context）里分配内存，语句结束自动释放，不用 `free`

2. **注册到系统目录** — `src/include/catalog/pg_proc.dat`：

   ```perl
   { oid => '9876', descr => 'sample function from the learning/ docs',
     proname => 'learning_hello', prorettype => 'text', proargtypes => 'text',
     prosrc => 'learning_hello' },
   ```
   - `oid`：必须唯一。用 `cd src/include/catalog && ./unused_oids` 找空闲的，`./duplicate_oids` 检查冲突（8000–9999 是留给开发中补丁用的区间）
   - `proname`：SQL 里的函数名；`prosrc`：C 函数名；`proargtypes`/`prorettype`：参数/返回类型
   - 不需要手写函数声明：编译时 `Gen_fmgrtab.pl` 会把它写进 `fmgrprotos.h` 和 `fmgr_builtins[]`

3. **目录版本号** — `src/include/catalog/catversion.h` 的 `CATALOG_VERSION_NO`：改了系统目录就要改这个数字，它会让旧数据目录无法被新程序误用（会提示需要重新 `initdb`）

4. **回归测试** — `src/test/regress/sql/misc_functions.sql` 和 `expected/misc_functions.out` 末尾加了一条用例

### 5.2 前后对比（手动版）

**原版（改动前）**：

```bash
cd ~/pg-learn
git worktree add --detach ~/pg-before-src "$(git log --format=%H -1 --grep='^learning: add learning_hello')^"
cd ~/pg-before-src
./configure --prefix=$HOME/pg-before --enable-debug --without-icu && make -j$(nproc) && make install
~/pg-before/bin/initdb -D ~/pg-before-data -U postgres
~/pg-before/bin/pg_ctl -D ~/pg-before-data -l ~/pg-before-data/server.log -o "-p 5433" start
~/pg-before/bin/psql -p 5433 -U postgres -d postgres -c "SELECT learning_hello('WSL');"
```

期望输出（原版没有这个函数）：

```text
ERROR:  function learning_hello(unknown) does not exist
LINE 1: SELECT learning_hello('WSL');
               ^
DETAIL:  There is no function of that name.
```

**修改版**：按第 4.4、4.5 节编译 `~/pg-learn`，然后：

```bash
~/pg-after/bin/psql -p 5434 -U postgres -d postgres -c "SELECT learning_hello('WSL');"
```

期望输出：

```text
                        learning_hello
---------------------------------------------------------------
 Hello, WSL! (from learning_hello in your modified PostgreSQL)
(1 row)
```

还可以看看函数在系统目录里的样子：

```sql
SELECT oid, proname, prosrc, prorettype::regtype FROM pg_proc WHERE proname = 'learning_hello';
\df+ learning_hello
```

### 5.3 前后对比（一键脚本）

```bash
cd ~/pg-learn
bash learning/demo.sh check     # 检查依赖
bash learning/demo.sh all       # 编译原版(5433)+修改版(5434)，启动，对比输出
bash learning/demo.sh stop      # 停掉两个服务
bash learning/demo.sh clean     # 删除 ~/pg-before* ~/pg-after*，复原源码目录
```

`compare` 阶段会依次打印 BEFORE（报错）、AFTER（问候语）以及代码改动的 `git diff --stat`。日志在 `~/pg-before.make.log`、`~/pg-after.make.log`、`~/pg-*-data/server.log`。

---

## 6. 如何自己改代码（通用流程）

1. **找位置**：`git grep -n '关键字'`。例如想知道某个报错从哪来：`git grep -n 'does not exist' src/backend/parser`
2. **改代码**：C 代码风格参考周围代码（tab 缩进、`/* */` 注释）
3. **增量编译**：在源码根目录 `make -j$(nproc) && make install`（只会重编改动过的文件，很快）
4. **重启服务**：`pg_ctl -D ~/pg-after-data restart`
   - 改了 `*.dat` 系统目录 / `catversion.h` → 必须**删掉数据目录重新 `initdb`**：
     `pg_ctl -D ~/pg-after-data stop; rm -rf ~/pg-after-data; initdb -D ~/pg-after-data -U postgres`
5. **测试**：`make check`（在临时实例上跑全部回归测试，约 1~2 分钟）。失败时看 `src/test/regress/regression.diffs`
6. **看改动**：`git diff`、`git diff --stat`

练习建议（由易到难）：

- 改 `learning_hello` 的问候语 → 重新编译 → 重启 → 看到新文字（改 C 代码不用重新 initdb）
- 仿照 `learning_hello` 加一个 `learning_add(int4, int4) returns int4`（用 `PG_GETARG_INT32` / `PG_RETURN_INT32`，记得换一个新 OID，并重新 initdb）
- 在 `exec_simple_query()` 里加一行 `elog(LOG, "learning: got query: %s", query_string);`，然后看 server.log
- 不改内核也能加函数：看 `contrib/` 里的扩展（如 `contrib/isn`、`contrib/citext`），用 `CREATE EXTENSION` 加载

---

## 7. 调试

### 7.1 看日志

```bash
tail -f ~/pg-after-data/server.log
```

在 `psql` 里临时提高日志级别、记录所有 SQL：

```sql
SET client_min_messages = debug1;      -- 调试信息直接显示在 psql 里
ALTER SYSTEM SET log_statement = 'all';
SELECT pg_reload_conf();
```

在 C 代码里打日志：`elog(LOG, "x = %d", x);`（`LOG` 写到 server.log；`NOTICE` 会显示给客户端；`ERROR` 会中止当前语句）。

### 7.2 用 gdb 调试一个 backend

每个连接是一个独立进程，所以要 attach 到**你那个连接的** backend：

```bash
# 终端 1：
psql -p 5434 -U postgres -d postgres
postgres=# SELECT pg_backend_pid();      -- 例如 12345

# 终端 2：
gdb -p 12345 ~/pg-after/bin/postgres
(gdb) break learning_hello
(gdb) continue

# 回到终端 1：
postgres=# SELECT learning_hello('gdb');  -- 会卡住，因为停在断点

# 终端 2：
(gdb) bt                 # 看调用栈：从 PostgresMain → exec_simple_query → ... → learning_hello
(gdb) next               # 单步
(gdb) print name         # 打印变量
(gdb) continue
```

> 如果 attach 报 `ptrace: Operation not permitted`：`echo 0 | sudo tee /proc/sys/kernel/yama/ptrace_scope`
> 想单步看得更清楚，可以用 `./configure ... CFLAGS="-O0 -g"` 关闭优化后重新编译。

`bt` 的输出正好对应第 3.3 节的流程，是学习代码结构最直观的办法。

---

## 8. 常见问题

| 现象 | 原因 / 解决 |
|---|---|
| `configure: error: bison not found`（或 flex），或 make 报 `gram.c` 缺失 | 没装 `bison flex`，见 4.2 |
| `configure: error: readline library not found` | 装 `libreadline-dev`，或加 `--without-readline` |
| `configure: error: ICU library not found` | 加 `--without-icu`，或装 `libicu-dev pkg-config` |
| `$'\r': command not found` | 在 `/mnt/c` 下 clone 导致 CRLF。回到 `~` 重新 clone |
| 启动报 `database files are incompatible with server` / catversion 不匹配 | 改了系统目录，删除数据目录重新 initdb |
| `could not bind ... Address already in use` | 端口被占（例如系统装了 postgresql 占 5432），换 `-o "-p 5434"` |
| 修改后看不到效果 | 忘了 `make install` 或忘了重启服务；用 `which psql` 确认用的是 `~/pg-after/bin` 下的 |

---

## 9. 延伸阅读

- 官方文档（内核部分）：<https://www.postgresql.org/docs/devel/internals.html>
- 源码里的 README：`src/backend/access/heap/README.HOT`、`src/backend/access/nbtree/README`、`src/backend/optimizer/README`、`src/backend/utils/mmgr/README`
- 如何写 C 函数：<https://www.postgresql.org/docs/devel/xfunc-c.html>
- 系统目录初始数据格式：<https://www.postgresql.org/docs/devel/bki.html>
