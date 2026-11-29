# 部署与操作手册

更新：2026-11-29。下列是部署与保留数据升级的运行步骤，不是本轮已部署的证据。真实环境执行记录在[任务板](../TASK_BOARD.md)。

首次部署按[填写配置](#1-环境与配置)、[构建并启动](#2-手动构建和启动)的顺序执行。已有实例按[保留数据升级](#8-s1保留数据升级验证与回退)或[问题级证据部署](#9-s3问题级证据部署与回退)选择对应步骤。

## 1. 环境与配置

Python 3.11以上；Docker镜像基于Python 3.12，Compose使用PostgreSQL 17.6、OpenSearch 3.0单节点。应用分API和CPU Docling Worker，Embedding与Reranker由运行方单独提供。详细模型协议见[模型接入](MODEL_INTEGRATION.md)。

### 1.1 选择实际配置文件

| 启动方式 | 读取位置 | 填写方式 |
| --- | --- | --- |
| 部署脚本 | 默认仓库根目录的 `.env.production`，也接受第一个参数指定的文件 | Compose 用该文件做变量替换，只把 compose 文件声明的值交给对应容器。同名的已导出 shell 变量优先 |
| 本地 Python / `make run` | Settings 读取进程环境，再从当前目录的 `.env` 补充 | 默认 development / memory，无需文件或密钥。按需在根目录 `.env` 写覆盖项，例如 `CUEKB_MAX_UPLOAD_BYTES=10485760` |
| 仓库根目录 `.env.example` | 供首次部署复制 | 唯一模板，列出基础 Compose 的 30 项输入。省略可选项使用 Compose 默认值 |

**新服务器**在仓库根目录执行。第一条命令以 600 权限创建文件，目标已存在时拒绝覆盖。

```sh
(umask 077; set -C; cat .env.example > .env.production)
vi .env.production
docker compose --env-file .env.production config --quiet
```

**已有服务器**沿用原 `.env.production` 或原先传给脚本的自定义文件。原模板中的可选项均有默认值，按需补充即可。若曾直接编辑并使用旧的受 Git 跟踪的模板，更新代码前先把实际文件保存为受保护的运行文件，例如在旧版本执行 `(umask 077; set -C; cat deploy/production.env.example > .env.production)`。目标已存在时保留原文件，人工合并需要的配置，确认运行文件完整后再处理模板的 Git 差异。已有本地开发 `.env` 可原样使用。

**使用过校准或 voice 的服务器**在重新创建 API 前，按[校准配置](#7-相关性校准配置)或[旧语音客户端兼容](#91-兼容现有-voice-客户端)保留对应设置。两项同时启用时，在原 `.env.production` 里写一行 `COMPOSE_FILE=docker-compose.yml:deploy/compose.retrieval-calibration.yaml:deploy/compose.voice-compat.yaml`。已有其他 Compose 扩展时，将所需文件追加到原列表。每次命令均在仓库根目录执行。

### 1.2 生产必填项

下表的命令用于**首次部署**。在终端分别执行，把每次生成的值填入对应行。dotenv 不执行命令。运行文件中的五项都须非空，模板故意留空，防止示例密码被用于部署。

| 配置项 | 必填 | 作用与约束 | 生成示例 |
| --- | --- | --- | --- |
| `CUEKB_POSTGRES_PASSWORD` | 是 | 初始化 PostgreSQL 用户 cuekb，同时拼入应用连接 URL。新部署使用十六进制可避免 URL 转义问题。既有卷须匹配实际数据库密码 | `openssl rand -hex 32` |
| `CUEKB_OPENSEARCH_INITIAL_ADMIN_PASSWORD` | 是 | OpenSearch 镜像启动所需的初始管理员密码。使用含大小写、数字及特殊字符的强密码 | `printf 'Aa9!%s\n' "$(openssl rand -hex 32)"` |
| `CUEKB_API_KEY_PEPPER` | 是 | 用于 API Key 摘要和短期证据包签名，至少 32 字符。保留原值以验证已签发的业务 Key | `openssl rand -hex 32` |
| `CUEKB_BOOTSTRAP_API_KEY` | 是 | 初始化和管理系统的管理员 Bearer Key，至少 24 字符。业务客户端使用另行签发的 KB Key | `openssl rand -hex 32` |
| `CUEKB_MODEL_CONFIG_KEY` | 是 | API 和 Worker 共享的模型凭据加密密钥，至少 32 字符。随 PG 备份安全保管，恢复时使用原值 | `openssl rand -hex 32` |

### 1.3 生产可选项

示例值也是默认值，标注“默认空”的项目除外。候选数量和时限仍受请求预算与服务端硬上限约束，见[系统约束](SYSTEM_CONSTRAINTS.md#3-默认预算与硬上限)。

| 配置项 | 必填 | 作用 | 填写示例 |
| --- | --- | --- | --- |
| `CUEKB_API_IMAGE` | 否 | 已构建的 API 镜像标签，须与 docker build 的 -t 一致 | `cuekb-api:latest` |
| `CUEKB_WORKER_IMAGE` | 否 | 已构建的 Worker 镜像标签 | `cuekb-worker:latest` |
| `CUEKB_MAX_UPLOAD_BYTES` | 否 | 单份上传原件大小上限，字节 | `52428800` |
| `CUEKB_WORKER_POLL_SECONDS` | 否 | Worker 空闲时轮询间隔，秒 | `1` |
| `CUEKB_WORKER_LEASE_SECONDS` | 否 | Worker 任务租约时长，秒 | `300` |
| `CUEKB_WORKER_MAX_ATTEMPTS` | 否 | Worker 任务领取尝试上限，含首次 | `3` |
| `CUEKB_WORKER_MODEL_TIMEOUT_MS` | 否 | Worker 调用外部模型的超时，毫秒 | `120000` |
| `CUEKB_VECTOR_DIMENSION` | 否 | 初始索引的向量维度，须匹配实际 Embedding 输出。变更已建索引走 generation 流程 | `1024` |
| `CUEKB_OPENSEARCH_TIMEOUT_MS` | 否 | OpenSearch 请求时限，毫秒 | `500` |
| `CUEKB_KEYWORD_CANDIDATES` | 否 | 初始 BM25 候选数，V2 最多 100 | `50` |
| `CUEKB_VECTOR_CANDIDATES` | 否 | 初始向量候选数，V2 最多 100 | `50` |
| `CUEKB_RERANK_CANDIDATES` | 否 | 重排候选窗口，至少覆盖请求 top_k，最多 100 | `30` |
| `CUEKB_SEARCH_DEADLINE_MS` | 否 | 搜索和问题级证据请求的总时限，毫秒 | `900` |
| `CUEKB_MODEL_TIMEOUT_MS` | 否 | 在线模型请求的阶段时限，毫秒 | `400` |
| `CUEKB_RERANK_MIN_REMAINING_MS` | 否 | 允许启动重排所需的最少剩余毫秒数 | `180` |
| `CUEKB_RERANK_ENABLED` | 否 | 是否使用门户已配置的 Reranker。关闭填 false | `true` |
| `CUEKB_RELATION_CANDIDATES` | 否 | related 路径的初始一跳关系候选数，V2 最多 50 | `30` |
| `CUEKB_RELATION_TIMEOUT_MS` | 否 | 读取关系候选的阶段时限，毫秒 | `100` |
| `CUEKB_CONTEXT_MAX_CHUNKS` | 否 | 每个命中的上下文块数上限 | `8` |
| `CUEKB_CONTEXT_PER_HIT_CHARS` | 否 | 每个命中的上下文字符上限 | `4000` |
| `CUEKB_CONTEXT_MAX_CHARS` | 否 | 搜索响应累计上下文字符上限 | `12000` |
| `CUEKB_V2_MAX_INFLIGHT` | 否 | 单个 API 进程同时借用生产检索客户端的上限，容量满时返回 503 | `16` |
| `CUEKB_V2_MAX_EVIDENCE_BYTES` | 否 | V2 搜索 hits 的 UTF-8 JSON 字节预算上限 | `128000` |
| `CUEKB_EVIDENCE_PACKAGE_TTL_SECONDS` | 否 | 短期证据包有效期，5–300 秒 | `30` |
| `CUEKB_EVIDENCE_RESPONSE_MAX_BYTES` | 否 | 问题级证据完整响应上限，16384–1048576 字节 | `256000` |

### 1.4 容器固定值与本地开发

Compose 已指定服务地址、角色、卷及端口。以下项目无需填入生产运行文件。直接运行 Python 时，可在本地 `.env` 覆盖 Settings 字段。

| 配置项 | 必填 | 用途与示例 |
| --- | --- | --- |
| `CUEKB_ENV` | 否 | 环境标识，本地默认 `development`，Compose 固定 `production` |
| `CUEKB_BACKEND` | 否 | 本地默认 `memory`，Compose 固定 `production`，后者使用 PG、OpenSearch 并校验密钥 |
| `CUEKB_PROCESS_ROLE` | 否 | 角色校验，本地默认 `api`，Compose 按服务设为 `api` 或 `worker` |
| `CUEKB_DATABASE_URL` | 直接运行生产后端时须可连接 | SQLAlchemy 连接串，本地示例 `postgresql+psycopg://cuekb:cuekb@localhost:5432/cuekb`。Compose 用 PG 密码和内部服务名生成 |
| `CUEKB_OPENSEARCH_URL` | 直接运行生产后端时须可连接 | 搜索服务地址，本地示例 `http://localhost:9200`，容器内为 `http://opensearch:9200` |
| `CUEKB_OPENSEARCH_INDEX_PREFIX` | 否 | 索引名前缀，默认及容器内均为 `cuekb` |
| `CUEKB_STORAGE_PATH` | 否 | 原件目录，本地 `data/originals`，容器内共享卷为 `/data/originals` |
| `CUEKB_HOST`、`CUEKB_PORT`、`CUEKB_LOG_LEVEL` | 否 | Settings 默认 `127.0.0.1`、`8080`、`INFO`。当前启动命令由 Uvicorn 参数决定监听与日志，例如 `--host 127.0.0.1 --port 8080 --log-level info` |
| `CUEKB_WORKER_PARSE_TIMEOUT_SECONDS` | 否 | 直接运行 Worker 的原件解析超时，默认 `180` 秒。Compose 沿用程序默认 |
| `CUEKB_V2_REFILL_MIN_REMAINING_MS` | 否 | 直接运行 API 时允许补召回所需的最少剩余时间，默认 `180` 毫秒。Compose 沿用程序默认 |
| `CUEKB_EXACT_IDENTIFIER_PATTERN` | 否 | 自动路由识别精确标识符的正则，直接运行 API 的自定义示例 `^SKU-[0-9]+$`。Compose 使用 [Settings](../src/cuekb/config.py) 的默认表达式 |

API 默认映射宿主机 8085 至容器 8080。PG 和关闭 security plugin 的 OpenSearch 仅在内部网络提供服务。对外访问由运行方配置 HTTPS 和访问控制。

**模型服务在门户配置。** 首次启用生产检索和入库时，填写 Embedding 的 `embedding_base_url`（如 `https://embedding.example.org/v1`）、`embedding_model`（服务实际模型名）及 `embedding_api_key`（服务签发的 Key）。Reranker 可整组留空；启用时填写其独立的 `reranker_base_url`、`reranker_model` 和 `reranker_api_key`。已有凭据的更新可省略 Key 以沿用保存值。协议与更换模型流程见[模型接入](MODEL_INTEGRATION.md)。

## 2. 手动构建和启动

按当前锁文件用venv/pip构建；Worker先安装CPU Torch，镜像构建和部署分离：

```sh
docker build --target api -t cuekb-api:latest .
docker build --target worker -t cuekb-worker:latest .
./scripts/deploy-production.sh
```

启动成功后访问 `http://127.0.0.1:8085/portal/`。自定义镜像标签须写入env中的`CUEKB_API_IMAGE`/`CUEKB_WORKER_IMAGE`。部署脚本只做Compose检查及`up --no-build`，不自动构建或拉取应用镜像。PostgreSQL首次在空数据目录启动时自动初始化当前完整结构；API/Worker等待PG和OS健康后启动。健康检查不代表模型质量已验收。

Worker 镜像构建时从 Hugging Face 和 ModelScope 下载固定版本的模型文件，逐个校验 SHA256，并检查 TorchVision 的 CPU 算子。请让构建环境可以访问这两个模型来源。运行时 PDF 解析从镜像内读取 OCR、版面和表格模型。文件版本与校验值见 [Docling 模型清单](../deploy/docling-models.lock)。

检查`GET /v2/health`、`GET /v2/ready`与`/portal/`。部署脚本的宿主机探针使用兼容旧版curl的`--fail --silent --show-error`，带连接/单次请求超时及有界重试。旧脚本若报`--fail-with-body: is unknown`，将该选项替换为`--fail --show-error`后重跑脚本即可，无需为此重建应用镜像。生产业务API使用Bearer Key；健康和ready公开但不返回凭据。创建业务Key并授予目标KB read/write/admin，第三方查询不要使用bootstrap。

知识库通过Portal的“知识库管理”或`python -m cuekb.admin ... kb create`创建；命令复用HTTP API，不直接写数据库。创建、列举、业务Key签发和授权的可执行命令，以及第三方所需的Base URL、业务Key和KB UUID，统一见[接入说明](INTEGRATION_GUIDE.md#6-创建知识库与第三方配置)。更新应用后须重新构建API镜像才能使用新页面及命令模块。

## 3. 空库初始化与搜索投影

包内`cuekb/migrations/0001_baseline.sql`及后续顺序迁移是schema定义来源；`db/schema.sql`由`scripts/export-db-schema.py`导出。二者共用同一checksum迁移链，不独立编辑。Compose将它只读挂载到PostgreSQL官方初始化目录；数据库首次使用空数据目录时自动执行，无需手工数据库指令。该文件作为一个事务执行，初始化失败须先排查日志，不能将缺表数据库作为正常实例使用。

空数据目录首次自动执行导出的init SQL。已有数据目录不会重执行init SQL，采用第8节显式升级，不能删卷。`deploy-production.sh`仍只启动与检查，不自动升级；应用ready在缺schema/摘要失配时返回503 SCHEMA_UPGRADE_REQUIRED。API存活接口/管理端口可用于诊断，不把ready失败等同于进程退出。

在门户配置Embedding后，Worker为新文档创建带`lexical_revision=scope-lexical-v2.3`的V2搜索投影。更换Embedding、维度、输入模板或词法投影时，由系统管理员通过`POST /v2/index-generations`创建重建任务，省略`chunking_version`，等待ready后activate。维护锁期间内容写入409；已兼容的查询继续，缺少新词法revision的V2查询明确INDEX_UPGRADE_REQUIRED，不临时把旧字段当作新字段。该流程只重建搜索投影，不改变数据库结构。

需要新的解析/归属时，对文档单独执行V2 reprocess，检查新版本再publish；generation不会自动重切块。想恢复旧事实则用restore生成全新块ID、等待ready后发布。generation rollback只重建当前事实的旧模型投影。

## 4. 文档日常操作

1. 上传前整理清晰章节/表头；多产品映射用scope_bindings，不能把全篇metadata标签当成局部证据。
2. `POST /v2/documents`带幂等键，默认auto_publish=false。轮询Job，failed处理具体错误，ready用版本review接口/门户审核归属、必要章节、原文与索引后显式publish；操作见[接入说明](INTEGRATION_GUIDE.md#4-文件导入与审核发布)。
3. 更新时传document_id；发布前旧published仍可见。未成功入索引的任务不能切发布指针。
4. 下载原件用授权接口，不直接暴露存储目录。删除首先使PG不可见，OS通过outbox清理；原件与备份的物理保留另按运行方策略处理。
5. reprocess/restore的幂等重试保持原payload/key；未知结果先查询Job。不要反复生成新key创建重复任务。
6. 当前处理修订为evidence-v2.5，新增规范源树与词法预算分窗。旧发布事实不自动改写；结构缺失的版本可在审核子页“按当前结构重新解析原件”，审核新版本后发布。数据库升级与原件重处理是两步，generation不替代它们。

## 5. 备份与恢复

备份包括PG（正文、版本、ACL、模型配置、任务、关系）、原件volume、模型加密密钥、API Key pepper和部署配置；OS可重建，不替代权威备份。备份包含私有内容，需加密与访问控制。

灾难恢复须使用同一schema及应用版本的PG、原件和密钥备份，在隔离网络核对发布与权限；该流程不兼容任意旧数据库。使用generation重建投影，确认ready后再开放业务。不将旧OS快照直接连到较新PG并视为已一致。

## 6. 诊断

按trace_id检查HTTP状态、retrieval_status、degraded_reasons、executed/skipped stages、backend_calls、timings和字节。Worker记录parse/embedding/index/ready_or_publish阶段耗时及任务失败；不需要收集完整原文或全量候选作常规诊断。

- INDEX_UPGRADE_REQUIRED：先重建V2 projection，不调整调用方分数阈值掩盖。
- SEARCH_CONFIGURATION_CHANGED：模型/索引在请求中变更，有界重试新请求；不得复用旧向量。
- 搜索返回 HTTP 200 且 degraded_reasons 含 relevance_profile_invalid 时，本次使用未校准检索。按第 7 节核查挂载、读取权限和文件内容。
- SEARCH_CAPACITY_EXCEEDED：检查每进程容量、调用方并发及模型延迟；避免无限排队重试。
- DATABASE/SEARCH_BACKEND_UNAVAILABLE：检查连接、磁盘、OS只读block和健康，再重试；不把503转成无答案。
- degraded：看实际失败或省略原因；未配Reranker正常跳过，不应因此降级。
- keyword/vector_unavailable：也可能是OS返回HTTP 200但超时、提前终止或部分分片失败，不能只看HTTP状态判断召回完整。

OpenSearch磁盘水位、索引只读block或服务不健康时先修复资源，重跑失败的幂等任务并验证PG发布状态，不手工发布半成品。不得清理仍被PG可见指针引用的数据。性能测量流程见[验收方法](ACCEPTANCE.md)。

### 6.1 PDF 导入失败

门户在 10% 显示 `document_parse_failed` 时，查看 Worker 日志。旧镜像的 RapidOCR Torch 在首次加载时会尝试写入安装目录，日志可能反复停在 `Download size`。遇到这一现象时，使用修复版本重建 Worker。修复版的 `ingestion_parse_failed` 日志包含 `job_id`、`cause` 和 `attempt`。已有导入结束后，在仓库根目录执行以下命令。自定义 `CUEKB_WORKER_IMAGE` 时，使用对应标签。

```bash
docker build --target worker -t cuekb-worker:latest .
docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate worker
docker compose --env-file .env.production logs --tail=100 worker
```

已经终止的失败任务需要重新提交。要保留文档 ID，可在导入页填写「新版本所属文档 ID」，也可用 `POST /v2/documents/{document_id}/reprocess` 明确指定失败版本的 `source_version_id`。确认新任务进入待审核，并按[验收 7.5](ACCEPTANCE.md#75-s1文档核心与门户本批部署验收)检查格式与发布流程。

## 7. 相关性校准配置

基础部署支持 ranked 和 adaptive。默认未启用人工校准，adaptive 的 `diagnostics.selection.calibration_status=not_configured`。人工校准用于在特定绑定下拒收低相关候选。启用前先冻结文档、授权、模型配置 revision 和 active generation，在代表目标语言、知识库及查询类型的样本上人工标注相关与不相关。用include_diagnostics=true取得真实vector、rerank及adaptive lexical分项；不要用RRF名次或最终答案当标签。只从已返回命中采样会有选择偏差，须覆盖候选边界、无答案和困难负例，再独立验收。

校准输入为JSONL，每行一个人工标注评分；下面仅展示格式，实际值应从冻结运行复制，不能直接用于生产：

```json
{"sample_id":"query-001-hit-001","family":"technical-power","split":"calibration","channel":"vector","score":0.81,"relevant":true,"binding":{"embedding_model":"copy-actual-model","reranker_model":null,"config_revision":1,"active_generation":"copy-actual-generation","lexical_revision":"scope-lexical-v2.3","retrieval_path":"hybrid"}}
```

channel为vector、rerank或lexical；lexical是0—1的字面覆盖比例，其他分数采用实际服务的“越大越相关”方向。所有记录须同一binding；模型名、可空reranker名、revision和generation从授权的模型管理配置核对，空字符串和null须与实际一致。sample_id与channel组合唯一。calibration与test按family隔离，不能让同一产品/问题家族同时参与拟合和测试。

```sh
.venv/bin/python scripts/calibrate-retrieval.py \
  --records /secure/labelled-scores.jsonl \
  --output deploy/relevance/profile.json \
  --max-false-positive-rate 0.05
```

工具不调用模型/数据库；仅用calibration行在有限观察阈值中选择满足样本内误收上限且召回最高的阈值，拒绝无可用阈值、混合绑定、泄漏家族和不足标签。输出dataset hash、经验误收/召回和profile hash；test行只检查隔离，不参与拟合，效果需独立检索评测确认。每通道至少5正例、5负例及2家族只是工具下限。CLI不覆盖已有输出文件，应给新文件名，避免无意替换已发布配置。

通过独立 Compose 文件启用校准。将文件放入 `deploy/relevance`，让容器 UID 10001 可读。在已有运行文件 `.env.production` 中填写以下两行。路径在启用此扩展时必填，指向 API 容器内的校准 JSON。

```dotenv
COMPOSE_FILE=docker-compose.yml:deploy/compose.retrieval-calibration.yaml
CUEKB_V2_RELEVANCE_PROFILE_PATH=/etc/cuekb/relevance/profile.json
```

```sh
docker compose --env-file .env.production config --quiet
docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate api
```

校准按部署生效。启用前应覆盖此部署中共享该绑定的知识库和语种。本地 Python 可在 `.env` 指定绝对路径。校准 JSON 受 gitignore 保护，按运行配置保管。停用时从 `COMPOSE_FILE` 移去校准文件，再重新创建 API。

请求绑定精确匹配时状态applied；rerank阈值优先，否则向量/字面覆盖已校准信号按OR接受，无适用信号的候选保持未评估。模型、索引、配置或路径不匹配时状态binding_mismatch，门控不应用，继续有界检索且充分性仍unassessed；监控此状态，不把它当成低相关性已过滤。损坏、不可读或超限文件不再使检索返回409：响应以degraded_reasons=relevance_profile_invalid明确诊断，继续未校准检索且不使用失效阈值；adaptive的calibration_status=not_configured表示没有有效校准，需同时检查degraded_reasons。旧词法revision的有效文件返回binding_mismatch。修复文件或将CUEKB_V2_RELEVANCE_PROFILE_PATH留空后重新创建API，随后核对诊断；不会自动生成替代阈值。换generation或模型后重新录制/校准/验收，不只手工改绑定掩盖变化。

## 8. S1保留数据升级、验证与回退

本轮新增0003_review_drafts迁移，解除审核源身份对可替换chunks的外键，完整原始JSON与决定保留；schema版本必须为0003，API与Worker必须同时升级。已在旧版本审核派生出的文档版本保留历史，不自动删除或发布旧待办。

适用当前完整evidence-v2.4基线（部署提交fb4804c/aa57cd5系列）；更早/残缺结构及未知迁移checksum会拒绝，不自动猜测历史版本。需要重建API和Worker镜像。旧发布指针、ACL、实体、审核草稿及原件均保留；无需为升级重建OpenSearch generation。

先暂停业务上传并等待已有导入任务结束；升级器会拒绝存在queued/running任务的数据库。以下在**宿主机CueKB仓库目录**执行，使用默认镜像标签；自定义CUEKB_API_IMAGE/CUEKB_WORKER_IMAGE时构建为.env.production中的对应标签。不要输出或回传.env内容。

```bash
set -e
git pull --ff-only origin main
s1_api_container=$(docker compose --env-file .env.production ps -q api)
s1_worker_container=$(docker compose --env-file .env.production ps -q worker)
docker image tag "$(docker inspect --format '{{.Image}}' "$s1_api_container")" cuekb-api:before-s1
docker image tag "$(docker inspect --format '{{.Image}}' "$s1_worker_container")" cuekb-worker:before-s1
docker build --target api -t cuekb-api:latest .
docker build --target worker -t cuekb-worker:latest .
docker compose --env-file .env.production stop api worker
umask 077
s1_backup_dir="backups/s1-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$s1_backup_dir"
docker compose --env-file .env.production exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$s1_backup_dir/before-s1.dump"
docker compose --env-file .env.production run --rm --no-deps api cuekb-db upgrade
docker compose --env-file .env.production run --rm --no-deps api cuekb-db check
./scripts/deploy-production.sh .env.production
```

备份命令或upgrade/check任一步失败即停止执行后续命令，不要强行启动新Worker或删卷。upgrade成功输出revision=0003及0001/0002/0003校验摘要；单事务失败会回滚DDL和登记。提示schema_upgrade_requires_drained_ingestion_jobs时，使用下方旧镜像回退命令恢复处理，等任务完成后再次维护；提示unsupported_legacy_schema/schema_checksum_mismatch时回传错误码及运行提交，由开发者核对，不能手改ledger。

重新打开门户标签页载入新脚本。打开旧版本时可能显示legacy_unavailable：数据库升级不会伪造旧版本源树；需要树时选择重解析，旧发布版继续服务，完成审核后显式发布新版本。首次发布之前保留旧指针。新上传通用制度可选“通用制度 / 流程 / 非产品资料”，产品手册保持自动或产品模式。

**应用回退保留扩展schema，不执行DROP或向旧表覆盖恢复。** S1启用后先停止新增导入并让新Worker完成queued/running任务，再执行：

```bash
docker compose --env-file .env.production exec -T api cuekb-db rollback-check
docker compose --env-file .env.production stop api worker
CUEKB_API_IMAGE=cuekb-api:before-s1 CUEKB_WORKER_IMAGE=cuekb-worker:before-s1 docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate api worker
```

rollback-check必须成功且pending_jobs=0；旧Worker不能处理新修订的待执行任务。升级失败且新API尚未启动时，直接用旧镜像启动命令恢复即可，schema仍为事务前状态。回退应用后保留新扩展表、原件和备份；恢复历史业务事实依然通过restore产生新版本，不靠恢复旧ACL。整库备份恢复只用于灾难演练/隔离库，不在正常应用回退时覆盖生产新数据。

PDF/OCR 模型随 Worker 镜像交付。升级后按[验收 7.5](ACCEPTANCE.md#75-s1文档核心与门户本批部署验收)验证四种格式和发布流程，另外用实际扫描件确认 OCR。

## 9. S3问题级证据部署与回退

若部署早于审核修复 `8a5aacc`，先完成第 8 节的保留数据升级。当前 schema 检查通过后，安装问题级接口及通用字节预算只需重建 API 镜像并重新创建 API 容器。标准交付可直接使用基础 Compose。已有客户端仍发送 `delivery_profile=voice` 时，先检查第 9.1 节。

```bash
set -e
git pull --ff-only origin main
s3_api_container=$(docker compose --env-file .env.production ps -q api)
docker image tag "$(docker inspect --format '{{.Image}}' "$s3_api_container")" cuekb-api:before-s3
docker build --target api -t cuekb-api:latest .
docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate api
docker compose --env-file .env.production exec -T api cuekb-db check
curl --fail --silent --show-error http://127.0.0.1:8085/v2/ready
```

自定义 API 镜像标签时用 `.env.production` 中 `CUEKB_API_IMAGE` 的值构建。应用回退使用原镜像与对应的 Compose 配置。跨版本回退时，若客户端已经发送 `max_model_view_bytes`，先切换到旧版本支持的请求。

```bash
docker compose --env-file .env.production stop api
CUEKB_API_IMAGE=cuekb-api:before-s3 docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate api
curl --fail --silent --show-error http://127.0.0.1:8085/v2/ready
```

现场金标、证据包复验和时延采集按[问题级验收](ACCEPTANCE.md#77-s3问题级证据部署验收)执行。

### 9.1 兼容现有 voice 客户端

已使用 `cuekb.evidence/2.1` voice 的客户端仍可按登记文件接收精确计数。启用时两项均必填。先把当前消费端实际使用的 Hugging Face `tokenizer.json` 放在 `deploy/tokenizers/`，容器 UID 10001 需可读。路径指向 API 内文件。ID 最长 200 字符，使用与该文件对应的不可变标识。如果消费端已固定预期 ID，请沿用原值。

```dotenv
COMPOSE_FILE=docker-compose.yml:deploy/compose.voice-compat.yaml
CUEKB_EVIDENCE_VOICE_TOKENIZER_PATH=/etc/cuekb/tokenizers/tokenizer.json
CUEKB_EVIDENCE_VOICE_TOKENIZER_ID=voicechat@<实际提交哈希>
```

```sh
docker compose --env-file .env.production config --quiet
docker compose --env-file .env.production up -d --no-build --no-deps --force-recreate api
```

使用现有客户端验证 query/validate 和计数，必要时复验文件 hash。客户端改为 standard 后可移除该扩展并重新创建 API。精确注入预算仍由调用方对最终封装测量。
