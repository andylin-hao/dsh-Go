package io.github.ccch1mneyyy.dsh_app.phone.skills

import io.github.ccch1mneyyy.dsh_app.phone.Json
import io.github.ccch1mneyyy.dsh_app.phone.PhoneTasks
import io.github.ccch1mneyyy.dsh_app.phone.PhoneToolCatalog
import io.github.ccch1mneyyy.dsh_app.phone.ToolOutput

/**
 * Bounded per-task counter for remote computer agents: reminds the agent at most once per task to
 * save a reusable procedure after >=3 successful actions when no skill was used yet.
 */
internal class RemoteTaskMemoryTracker {
    private class State(var actions: Int = 0, var usedSkill: Boolean = false, var nudged: Boolean = false)

    private val states = object : LinkedHashMap<PhoneTaskTrace.OwnerKey, State>(MAX_TASKS, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<PhoneTaskTrace.OwnerKey, State>?) =
            size > MAX_TASKS
    }

    @Synchronized
    fun recordAction(
        owner: PhoneTasks.Owner,
        tool: String,
        packageName: String?,
        usedSkill: Boolean,
        learnsSkills: Boolean,
        ownPackage: String,
    ): String? {
        if (!owner.active) return null
        val key = PhoneTaskTrace.key(owner)
        val state = states.getOrPut(key) { State() }
        if (usedSkill) {
            state.usedSkill = true
            return null
        }
        if (tool in MUTATING_ACTIONS) state.actions++
        if (!learnsSkills || state.usedSkill || state.nudged || state.actions < MIN_ACTIONS_TO_NUDGE) return null
        val pkg = packageName?.let(PhoneTaskTrace::safePackage) ?: return null
        if (pkg == ownPackage) return null
        state.nudged = true
        // l10n:keep agent tool result
        return "[记忆提示] 本次在 $pkg 已完成多步操作。若这是可复用流程，任务结束前请调用 memory(op=\"save_procedure\") " +
            "存为参数化技能（或用 save_app_rule 记录弹窗/避坑）；一次性操作可忽略。"
    }

    @Synchronized
    fun markSaved(owner: PhoneTasks.Owner?) {
        if (owner == null || !owner.active) return
        states.getOrPut(PhoneTaskTrace.key(owner)) { State() }.usedSkill = true
    }

    companion object {
        private const val MAX_TASKS = 16
        private const val MIN_ACTIONS_TO_NUDGE = 3
        private val MUTATING_ACTIONS = setOf(
            PhoneToolCatalog.OPEN,
            PhoneToolCatalog.TAP,
            PhoneToolCatalog.TAP_XY,
            PhoneToolCatalog.TYPE,
            PhoneToolCatalog.SCROLL,
            PhoneToolCatalog.KEY,
            PhoneToolCatalog.INTENT,
        )
    }
}

/**
 * Modular, zero-prompt-bloat procedural memory MCP tool (`memory`) for remote computer agents
 * (Claude Code, Codex, Antigravity, OpenCode, Gemini CLI). Backed by the phone's single authoritative
 * [PhoneSkillStore] (procedures + executable scripts) and [PhoneAppMemoryStore] (Layer 1 popup
 * guards, deep-link shortcuts, and app quirks), so skills stay shared with local DSH and visible in
 * the phone's "Phone Skills" management UI.
 */
internal object PhoneRemoteMemory {
    const val TOOL_NAME = "memory"

    // l10n:keep agent tool catalog
    val TOOL_JSON: Map<String, Any?> = linkedMapOf(
        "name" to TOOL_NAME,
        "description" to "读写手机端模块化的操作记忆（跨 App 快捷流程脚本与 App 弹窗守卫/快捷入口），供本机与远程智能体共用，按需查询避免堆叠提示词。op: list(按app或query检索)、get(查看某技能脚本和失败记录)、save_procedure(保存或热修可回放的模块化流程，须字面选择器+参数化输入，存为trial)、save_app_rule(添加App弹窗跳过规则/深链快捷入口/注意点)、delete(删除过时技能或清空某App规则)。",
        "inputSchema" to linkedMapOf<String, Any?>(
            "type" to "object",
            "properties" to linkedMapOf<String, Any?>(
                "op" to linkedMapOf(
                    "type" to "string",
                    "enum" to listOf("list", "get", "save_procedure", "save_app_rule", "delete"),
                    "description" to "操作类型",
                ),
                "app" to linkedMapOf("type" to "string", "description" to "目标应用包名，如 com.tencent.mm"),
                "query" to linkedMapOf("type" to "string", "description" to "list 时的关键词筛选"),
                "name" to linkedMapOf("type" to "string", "description" to "技能名（phone-小写英文连字符，如 phone-wechat-open-chat）"),
                "display" to linkedMapOf("type" to "string", "description" to "save_procedure：短展示名（如 微信打开聊天）"),
                "description" to linkedMapOf("type" to "string", "description" to "save_procedure：一句话说明用途"),
                "when_to_use" to linkedMapOf("type" to "string", "description" to "save_procedure：适用时机"),
                "apps" to linkedMapOf(
                    "type" to "array",
                    "items" to linkedMapOf("type" to "string"),
                    "description" to "save_procedure：涉及的应用包名列表",
                ),
                "params" to linkedMapOf(
                    "type" to "array",
                    "items" to linkedMapOf("type" to "object"),
                    "description" to "save_procedure：参数定义 [{name, label}]；steps 中用 {\"parameter\":\"参数名\"} 引用",
                ),
                "steps" to linkedMapOf(
                    "type" to "array",
                    "items" to linkedMapOf("type" to "object"),
                    "description" to "save_procedure：可执行计划步骤（同 run.steps 语法；禁止坐标与临时 screen id，type.text 必须引用 parameter）",
                ),
                "entry" to linkedMapOf("type" to "string", "description" to "save_procedure：入口说明（可选）"),
                "pitfalls" to linkedMapOf("type" to "string", "description" to "save_procedure：易错点与调整建议（可选）"),
                "success" to linkedMapOf("type" to "string", "description" to "save_procedure：完成判定（可选）"),
                "handoff" to linkedMapOf("type" to "string", "description" to "save_procedure：何时交由用户接管（可选）"),
                "popup_guard" to linkedMapOf(
                    "type" to "object",
                    "description" to "save_app_rule：非破坏性弹窗关闭规则 {text?, desc?, view_id?, label?}",
                ),
                "shortcut" to linkedMapOf(
                    "type" to "object",
                    "description" to "save_app_rule：App 深链快捷入口 {name, url, description}",
                ),
                "quirk" to linkedMapOf("type" to "string", "description" to "save_app_rule：一句话 App 特性/注意点（<=80字）"),
            ),
            "required" to listOf("op"),
            "additionalProperties" to false,
        ),
    )

    fun handle(
        args: Map<String, Any?>,
        store: PhoneSkillStore,
        appMemory: PhoneAppMemoryStore,
        currentApps: (Set<String>) -> List<PhoneSkillScript.App>,
        onChanged: () -> Unit,
    ): ToolOutput {
        val op = args["op"] as? String ?: return err("Missing op.")
        return try {
            when (op) {
                "list" -> list(args, store, appMemory)
                "get" -> get(args, store)
                "save_procedure" -> saveProcedure(args, store, currentApps).also { if (!it.isError) onChanged() }
                "save_app_rule" -> saveAppRule(args, appMemory).also { if (!it.isError) onChanged() }
                "delete" -> delete(args, store, appMemory).also { if (!it.isError) onChanged() }
                else -> err("Unknown memory op: $op")
            }
        } catch (e: PhoneSkillProblem) {
            err("${e.code}: ${e.detail}")
        } catch (e: Exception) {
            err(e.message ?: e.javaClass.simpleName)
        }
    }

    private fun list(args: Map<String, Any?>, store: PhoneSkillStore, appMemory: PhoneAppMemoryStore): ToolOutput {
        val appFilter = (args["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val query = (args["query"] as? String)?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
        val skills = store.list().skills
            .filter { it.status.state != "suspended" }
            .filter { s -> appFilter == null || appFilter in s.document.apps }
            .filter { s ->
                query == null ||
                    s.document.name.lowercase().contains(query) ||
                    s.document.display.lowercase().contains(query) ||
                    s.document.description.lowercase().contains(query) ||
                    s.document.whenToUse.lowercase().contains(query) ||
                    s.document.apps.any { it.lowercase().contains(query) }
            }
            .sortedWith(
                compareBy<PhoneSkillSaved>(
                    { if (it.script != null) 0 else 1 },
                    { if (it.status.state == "active") 0 else 1 },
                    { -it.status.uses },
                    { -it.updatedAt },
                ),
            )
            .take(20)
            .map { s ->
                linkedMapOf<String, Any?>(
                    "name" to s.document.name,
                    "display" to s.document.display,
                    "description" to s.document.description,
                    "when_to_use" to s.document.whenToUse,
                    "apps" to s.document.apps,
                    "state" to s.status.state,
                    "has_script" to (s.script != null),
                    "params" to s.scriptParameterNames(),
                    "uses" to s.status.uses,
                    "needs_relearn" to s.status.needsRelearn,
                )
            }
        val profiles = appMemory.list()
            .filter { p -> appFilter == null || p.packageName == appFilter }
            .filter { p ->
                query == null ||
                    p.packageName.lowercase().contains(query) ||
                    p.shortcuts.any { it.name.contains(query) || it.description.lowercase().contains(query) } ||
                    p.quirks.any { it.lowercase().contains(query) }
            }
            .take(10)
            .map { it.toMap() }
        return ToolOutput(Json.write(linkedMapOf("skills" to skills, "app_profiles" to profiles)))
    }

    private fun get(args: Map<String, Any?>, store: PhoneSkillStore): ToolOutput {
        val name = (args["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return err("Missing name.")
        val skill = store.get(name)
        val payload = linkedMapOf<String, Any?>(
            "name" to skill.document.name,
            "display" to skill.document.display,
            "description" to skill.document.description,
            "when_to_use" to skill.document.whenToUse,
            "apps" to skill.document.apps,
            "state" to skill.status.state,
            "uses" to skill.status.uses,
            "recent" to skill.status.recent,
            "needs_relearn" to skill.status.needsRelearn,
            "sections" to skill.document.sections,
            "script" to skill.script,
        )
        return ToolOutput(Json.write(payload))
    }

    @Suppress("UNCHECKED_CAST")
    private fun saveProcedure(
        args: Map<String, Any?>,
        store: PhoneSkillStore,
        currentApps: (Set<String>) -> List<PhoneSkillScript.App>,
    ): ToolOutput {
        val name = (args["name"] as? String)?.trim() ?: return err("Missing name.")
        val display = (args["display"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return err("Missing display.")
        val description = (args["description"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return err("Missing description.")
        val whenToUse = (args["when_to_use"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: description
        val rawApps = (args["apps"] as? List<*>)?.mapNotNull { (it as? String)?.trim()?.takeIf(String::isNotEmpty) }.orEmpty()
        if (rawApps.isEmpty()) return err("apps must contain at least one package name.")
        val rawSteps = (args["steps"] as? List<*>)?.mapNotNull { it as? Map<String, Any?> }.orEmpty()
        if (rawSteps.isEmpty()) return err("steps must contain at least one executable plan step.")
        val rawParams = (args["params"] as? List<*>)?.mapNotNull { item ->
            val m = item as? Map<*, *> ?: return@mapNotNull null
            val pName = (m["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val pLabel = (m["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: pName
            linkedMapOf<String, Any?>("name" to pName, "label" to pLabel)
        }.orEmpty()

        val installedApps = currentApps(rawApps.toSet()).associateBy { it.packageName }
        val scriptApps = rawApps.distinct().map { pkg ->
            installedApps[pkg]?.toMap() ?: linkedMapOf<String, Any?>("package" to pkg)
        }
        val prior = runCatching { store.get(name) }.getOrNull()
        val nextRevision = ((prior?.script?.get("revision") as? Number)?.toInt() ?: 0) + 1
        val scriptMap = linkedMapOf<String, Any?>(
            "version" to 1,
            "revision" to nextRevision,
            "parameters" to rawParams,
            "steps" to rawSteps,
            "apps" to scriptApps,
        )

        val stepsSummary = rawSteps.mapIndexed { i, step ->
            val act = step["do"] as? String ?: "step"
            val on = (step["on"] as? Map<*, *>)?.let { m ->
                listOfNotNull(m["text"], m["desc"], m["view_id"]).firstOrNull()?.toString()
            }
            if (on != null) "${i + 1}. $act($on)" else "${i + 1}. $act"
        }.joinToString("\n")
        val sections = linkedMapOf(
            "entry" to ((args["entry"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "在 ${rawApps.joinToString(" / ")} 中启动"),
            "steps" to stepsSummary,
            "pitfalls" to ((args["pitfalls"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "若界面改版或弹窗遮挡，按实际屏幕调整后更新本技能"),
            "success" to ((args["success"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "核对最后一步返回的当前屏幕已达到目标状态"),
            "handoff" to ((args["handoff"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "遇到账号认证、付款、删除或无把握的敏感操作时交由用户接管"),
        )
        val doc = PhoneSkillDocument(
            name = name,
            display = display,
            description = description,
            whenToUse = whenToUse,
            apps = rawApps.distinct(),
            sections = sections,
            english = false,
        )
        val saved = store.upsertProcedure(doc, scriptMap)
        return ToolOutput(
            Json.write(
                linkedMapOf(
                    "saved" to true,
                    "name" to saved.document.name,
                    "state" to saved.status.state,
                    "revision" to nextRevision,
                    "params" to saved.scriptParameterNames(),
                ),
            ),
        )
    }

    private fun saveAppRule(args: Map<String, Any?>, appMemory: PhoneAppMemoryStore): ToolOutput {
        val pkg = (args["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return err("Missing app package.")
        var profile: PhoneAppProfile? = null
        (args["popup_guard"] as? Map<*, *>)?.let { raw ->
            val guard = PhonePopupGuard.fromMap(raw) ?: return err("Invalid or unsafe popup_guard.")
            profile = appMemory.addPopupGuard(pkg, guard)
        }
        (args["shortcut"] as? Map<*, *>)?.let { raw ->
            val shortcut = PhoneAppShortcut.fromMap(raw) ?: return err("Invalid shortcut.")
            profile = appMemory.addShortcut(pkg, shortcut)
        }
        (args["quirk"] as? String)?.takeIf { it.isNotBlank() }?.let { q ->
            profile = appMemory.addQuirk(pkg, q)
        }
        val saved = profile ?: return err("Provide at least one of popup_guard, shortcut, or quirk.")
        return ToolOutput(Json.write(linkedMapOf("saved" to true, "profile" to saved.toMap())))
    }

    private fun delete(args: Map<String, Any?>, store: PhoneSkillStore, appMemory: PhoneAppMemoryStore): ToolOutput {
        val name = (args["name"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val app = (args["app"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        if (name == null && app == null) return err("Provide name (skill) or app (profile) to delete.")
        if (name != null) store.delete(name)
        if (app != null) appMemory.clearApp(app)
        return ToolOutput(Json.write(linkedMapOf("deleted" to true, "name" to name, "app" to app)))
    }

    private fun err(message: String) = ToolOutput(Json.write(linkedMapOf("error" to message)), isError = true)
}
