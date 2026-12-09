# Contributing

感谢参与 EDA Workspace 的开发。提交变更前请阅读以下约定。

## 开发环境

- POSIX Shell（`/bin/sh`）
- `tclsh`，用于 Modulefile 语法检查
- `shellcheck`
- `csh` 或 `tcsh`，可选，用于验证 C Shell 初始化文件

## 代码风格

- 使用 POSIX Shell，不使用 Bash 专有语法
- 变量使用双引号包裹，避免空格和通配符问题
- 所有用户输入都要校验
- 命令脚本只负责参数解析和调用 LSF，公共逻辑放到 `lib/eda/`
- Modulefile 只设置软件环境和路径，默认策略放到 `etc/apps.d/`
- 用户可见的默认值变化要同步更新文档

## 测试

提交前运行：

```sh
sh tests/run.sh
shellcheck -S error bin/* lib/eda/*.sh etc/profile.d/eda.sh install.sh tests/run.sh
```

涉及 Modulefile 的变更，确认 `tclsh` 语法检查通过。涉及 C Shell 初始化的变更，手动验证重复 `source` 不会产生重复路径。

## 提交信息

使用 Conventional Commits：

```text
feat: 新功能
fix: 修复
refactor: 重构
docs: 文档
test: 测试
chore: 杂项
```

每个提交尽量只包含一个主题。用户可见的变更请更新 `CHANGELOG.md`。

## 新增命令

1. 在 `bin/` 增加 POSIX Shell 脚本
2. source `lib/eda/config.sh` 和 `lib/eda/common.sh`（如需要）
3. 使用 `eda_is_uint`、`eda_require_lsf` 等公共函数
4. 更新 `bin/eda-help`
5. 更新 `README.md` 和 `doc/user-guide.md`
6. 在 `tests/run.sh` 增加测试

## 新增软件或应用

1. 在 `modulefiles/<vendor>/<app>/<version>` 增加 Modulefile
2. Modulefile 只设置软件路径和 `EDA_APP`
3. 在 `etc/apps.d/<app>.conf` 增加默认策略
4. 按需在 LSF 中增加 Application Profile
5. 更新管理员指南并验证 `eda-run --dry-run`

## Pull Request 检查清单

- [ ] `sh tests/run.sh` 通过
- [ ] `shellcheck` 通过
- [ ] 文档已更新
- [ ] 没有硬编码密码、Token 或站点私有信息
- [ ] 变更范围清晰，没有无关格式化
