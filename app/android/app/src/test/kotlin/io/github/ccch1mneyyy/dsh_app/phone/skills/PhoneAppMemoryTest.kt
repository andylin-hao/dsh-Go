package io.github.ccch1mneyyy.dsh_app.phone.skills

import io.github.ccch1mneyyy.dsh_app.phone.A11yState
import io.github.ccch1mneyyy.dsh_app.phone.ActionLog
import io.github.ccch1mneyyy.dsh_app.phone.ActionResult
import io.github.ccch1mneyyy.dsh_app.phone.AppEntry
import io.github.ccch1mneyyy.dsh_app.phone.Availability
import io.github.ccch1mneyyy.dsh_app.phone.CollectResult
import io.github.ccch1mneyyy.dsh_app.phone.Either
import io.github.ccch1mneyyy.dsh_app.phone.IntentSpec
import io.github.ccch1mneyyy.dsh_app.phone.Json
import io.github.ccch1mneyyy.dsh_app.phone.PhoneAction
import io.github.ccch1mneyyy.dsh_app.phone.PhoneAppIdentity
import io.github.ccch1mneyyy.dsh_app.phone.PhoneCore
import io.github.ccch1mneyyy.dsh_app.phone.PhoneDriver
import io.github.ccch1mneyyy.dsh_app.phone.PhoneEnv
import io.github.ccch1mneyyy.dsh_app.phone.PhonePolicies
import io.github.ccch1mneyyy.dsh_app.phone.PhoneScreen
import io.github.ccch1mneyyy.dsh_app.phone.PhoneTasks
import io.github.ccch1mneyyy.dsh_app.phone.ScreenSnapshot
import io.github.ccch1mneyyy.dsh_app.phone.SysResult
import io.github.ccch1mneyyy.dsh_app.phone.SystemApi
import io.github.ccch1mneyyy.dsh_app.phone.SystemLaunch
import io.github.ccch1mneyyy.dsh_app.phone.TargetInfo
import io.github.ccch1mneyyy.dsh_app.phone.UserGate
import io.github.ccch1mneyyy.dsh_app.phone.a11y.Box
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ElementKind
import io.github.ccch1mneyyy.dsh_app.phone.a11y.FormattedScreen
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ScreenElement
import io.github.ccch1mneyyy.dsh_app.phone.runtime.ConditionCheck
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PhoneInterpreter
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PhonePlan
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PlanAction
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PlanOutcome
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PlanSelector
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PlanStep
import io.github.ccch1mneyyy.dsh_app.phone.runtime.RuntimeDispatch
import io.github.ccch1mneyyy.dsh_app.phone.runtime.RuntimeFrame
import io.github.ccch1mneyyy.dsh_app.phone.runtime.RuntimeHost
import io.github.ccch1mneyyy.dsh_app.phone.runtime.RuntimeWait
import io.github.ccch1mneyyy.dsh_app.phone.runtime.SkillContext
import java.time.LocalDate
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class PhoneAppMemoryTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun store(withGuestHome: Boolean = false): PhoneSkillStore {
        val rootfs = tmp.newFolder()
        if (withGuestHome) rootfs.resolve("root/.dsh").mkdirs()
        return PhoneSkillStore(rootfs, tmp.newFolder(), PhoneSkillValidation::clean, PhoneSkillValidation::redactLegacy)
    }

    private fun elem(id: Int, pkg: String, label: String, kind: ElementKind = ElementKind.ITEM) = ScreenElement(
        id = id,
        windowId = 1,
        packageName = pkg,
        ref = id,
        kind = kind,
        role = if (kind == ElementKind.INPUT) "input" else "button",
        label = label,
        fullText = label,
        bounds = Box(0, id * 50, 200, id * 50 + 40),
        clickable = true,
        longClickable = false,
        editable = kind == ElementKind.INPUT,
        password = false,
        secret = false,
        checkable = false,
        scroll = 0,
        horizontal = false,
        viewId = null,
        sensitiveWord = null,
        listId = null,
        parentId = null,
        fingerprint = "fp-$id-$label",
        key = "k-$id-$label",
    )

    private fun frame(pkg: String, vararg elements: ScreenElement): RuntimeFrame {
        val list = elements.toList()
        val text = list.joinToString("\n") { "[${it.id}] ${it.label}" }
        return RuntimeFrame(
            ScreenSnapshot("s1", text, "App", pkg),
            FormattedScreen(text, list, list.size, false, list.map { it.key }.toSet(), 0),
            list.map { it.observationKey },
            complete = true,
        )
    }

    @Test
    fun popupGuardsRejectUnsafeConfirmationOrDestructiveButtons() {
        assertTrue(PhonePopupGuard.isSafe(PhonePopupGuard(text = "跳过广告")))
        assertTrue(PhonePopupGuard.isSafe(PhonePopupGuard(desc = "关闭弹窗")))
        assertFalse(PhonePopupGuard.isSafe(PhonePopupGuard(text = "确认支付")))
        assertFalse(PhonePopupGuard.isSafe(PhonePopupGuard(text = "允许")))
        assertFalse(PhonePopupGuard.isSafe(PhonePopupGuard(text = "删除")))
        assertFalse(PhonePopupGuard.isSafe(PhonePopupGuard(text = "OK")))
        assertFalse(PhonePopupGuard.isSafe(PhonePopupGuard(text = "验证码")))
    }

    @Test
    fun remoteMemorySavesModularProcedureWorksWithoutGuestRootfsAndBuildsPerAppHints() {
        val skills = store(withGuestHome = false)
        val appMemory = PhoneAppMemoryStore(tmp.newFolder())
        var hintUpdates = 0

        val saveOut = PhoneRemoteMemory.handle(
            args = mapOf(
                "op" to "save_procedure",
                "name" to "phone-wechat-open-chat",
                "display" to "微信打开聊天",
                "description" to "在微信里按联系人名字搜索并打开聊天窗口",
                "when_to_use" to "需要进入某位微信联系人的聊天页时",
                "apps" to listOf("com.tencent.mm"),
                "params" to listOf(mapOf("name" to "contact", "label" to "联系人")),
                "steps" to listOf(
                    mapOf("do" to "tap", "on" to mapOf("desc" to "搜索")),
                    mapOf("do" to "type", "text" to mapOf("parameter" to "contact")),
                    mapOf("do" to "tap", "on" to mapOf("text" to mapOf("parameter" to "contact"))),
                ),
            ),
            store = skills,
            appMemory = appMemory,
            currentApps = { listOf(PhoneSkillScript.App("com.tencent.mm", 2800L)) },
            onChanged = { hintUpdates++ },
        )
        assertFalse(saveOut.text, saveOut.isError)
        assertEquals(1, hintUpdates)
        val savedJson = Json.parse(saveOut.text) as Map<*, *>
        assertEquals("trial", savedJson["state"])
        assertEquals(1L, (savedJson["revision"] as Number).toLong())

        // Add Layer 1 shortcut & quirk for the same app.
        val ruleOut = PhoneRemoteMemory.handle(
            args = mapOf(
                "op" to "save_app_rule",
                "app" to "com.tencent.mm",
                "popup_guard" to mapOf("text" to "暂不开启", "label" to "关闭弹窗"),
                "quirk" to "搜索框需要先点一次放大镜图标",
            ),
            store = skills,
            appMemory = appMemory,
            currentApps = { emptyList() },
            onChanged = { hintUpdates++ },
        )
        assertFalse(ruleOut.text, ruleOut.isError)
        assertEquals(2, hintUpdates)

        // Hints are scoped strictly per-package (zero cross-app bloat).
        val hints = PhoneAppMemoryStore.buildHints(skills.list().skills, appMemory.list())
        val wechatHint = hints["com.tencent.mm"]
        assertNotNull(wechatHint)
        assertTrue(wechatHint!!, wechatHint.contains("phone-wechat-open-chat(contact)"))
        assertTrue(wechatHint, wechatHint.contains("可run/试用"))
        assertTrue(wechatHint, wechatHint.contains("搜索框需要先点一次放大镜图标"))
        assertNull(hints["com.taobao.taobao"])

        // Rejects hardcoded type text (enforces parameterized reusable procedures).
        val badOut = PhoneRemoteMemory.handle(
            args = mapOf(
                "op" to "save_procedure",
                "name" to "phone-bad-hardcoded",
                "display" to "硬编码测试",
                "description" to "硬编码输入测试",
                "apps" to listOf("com.tencent.mm"),
                "steps" to listOf(mapOf("do" to "type", "text" to "张三")),
            ),
            store = skills,
            appMemory = appMemory,
            currentApps = { emptyList() },
            onChanged = {},
        )
        assertTrue(badOut.isError)
    }

    @Test
    fun interpreterAutoDismissesSafePopupGuardOnceAndContinuesSkillPlan() {
        val appMemory = PhoneAppMemoryStore(tmp.newFolder())
        val pkg = "com.example.shop"
        val adFrame = frame(pkg, elem(1, pkg, "跳过广告"), elem(2, pkg, "限时活动"))
        val mainFrame = frame(pkg, elem(3, pkg, "搜索"), elem(4, pkg, "我的"))
        val doneFrame = frame(pkg, elem(5, pkg, "搜索框", ElementKind.INPUT))

        var current = adFrame
        val dispatched = mutableListOf<String>()
        val host = object : RuntimeHost {
            override fun check() = null
            override fun nowMs() = 1_000L
            override fun observe() = RuntimeDispatch(PlanOutcome.DONE, current)
            override fun reference(screenId: String) = null
            override fun dispatch(
                action: PlanAction,
                frame: RuntimeFrame?,
                target: ScreenElement?,
                wait: RuntimeWait,
            ): RuntimeDispatch {
                val label = target?.label ?: action.toString()
                dispatched += label
                current = when (label) {
                    "跳过广告" -> mainFrame
                    "搜索" -> doneFrame
                    else -> current
                }
                return RuntimeDispatch(PlanOutcome.DONE, current)
            }

            override fun await(frame: RuntimeFrame, wait: RuntimeWait): RuntimeDispatch {
                val met = wait.condition?.invoke(current) ?: ConditionCheck.Met
                return RuntimeDispatch(if (met == ConditionCheck.Met) PlanOutcome.DONE else PlanOutcome.EXPECT_FAILED, current)
            }
        }

        val plan = PhonePlan(listOf(PlanStep(PlanAction.Tap(PlanSelector.Literal(text = "搜索")))))
        // Without popupGuard (normal non-skill run): fails fast on ad screen.
        val plain = PhoneInterpreter(host).run(plan, { 10_000L })
        assertEquals(PlanOutcome.NOT_FOUND, plain.outcome)
        assertTrue(dispatched.isEmpty())

        // With popupGuard (compiled skill replay): safely dismisses ad popup and completes target step.
        val healed = PhoneInterpreter(host).run(plan, { 10_000L }, popupGuard = appMemory::matchPopupGuard)
        assertEquals(PlanOutcome.DONE, healed.outcome)
        assertEquals(listOf("跳过广告", "搜索"), dispatched)
    }

    @Test
    fun coreAppendsPerAppHintOnScreenAndReturnsStructuredBreakpointHandoffOnSkillFailure() {
        val pkg = "com.tencent.mm"
        val currentFrame = frame(pkg, elem(1, pkg, "通讯录"))
        val driver = object : PhoneDriver {
            override val screen = PhoneScreen.MAIN
            override fun availability() = Availability(true)
            override fun foregroundPackage() = pkg
            override fun observe(detail: Boolean, image: Boolean) = currentFrame.snapshot
            override fun runtimeFrame(screenId: String) = currentFrame
            override fun awaitRuntime(wait: RuntimeWait) = RuntimeDispatch(PlanOutcome.DONE, currentFrame)
            override fun collect(screenId: String, listElementId: Int, maxPages: Int, until: String?) =
                CollectResult(emptyList(), 0, "done", null)
            override fun target(screenId: String, elementId: Int): TargetInfo? = null
            override fun perform(action: PhoneAction) = ActionResult(true, "done", currentFrame.snapshot)
            override fun open(target: PhoneAppIdentity) = ActionResult(true, "done", currentFrame.snapshot)
        }
        val core = PhoneCore(object : PhoneEnv {
            override fun enabled() = true
            override fun policies() = PhonePolicies()
            override fun isLocked() = false
            override fun a11yState() = A11yState.CONNECTED
            override fun backgroundUnavailable() = "unavailable"
            override fun zone() = ZoneId.of("Asia/Shanghai")
            override fun notifyFix(kind: String) {}
            override fun sleep(ms: Long) {}
            override fun driver(screen: PhoneScreen) = if (screen == PhoneScreen.MAIN) driver else null
            override fun gate(): UserGate? = null
            override fun appSkillHint(packageName: String) =
                if (packageName == pkg) "[当前应用可用技能($pkg): phone-wechat-open-chat(contact)「微信打开聊天」[可run]]" else null
            override fun resolvePlanSkill(name: String, params: Map<String, Any?>, owner: PhoneTasks.Owner): Either<String, PhonePlan> {
                val plan = PhonePlan(listOf(PlanStep(PlanAction.Tap(PlanSelector.Literal(text = "搜索")))))
                    .attachSkillContext(
                        SkillContext(
                            name = name,
                            display = "微信打开聊天",
                            appsChanged = true,
                            pitfalls = "若顶部搜索入口隐藏，先下拉聊天列表",
                            stepSummaries = listOf("1. tap(搜索)", "2. type(<contact>)"),
                        ),
                    )
                return Either.Right(plan)
            }
            override fun system() = object : SystemApi {
                override fun apps() = emptyList<AppEntry>()
                override fun isInstalled(pkg: String) = true
                override fun prepareLaunch(app: AppEntry) = Either.Left("unused")
                override fun prepareUrl(url: String) = Either.Left("unused")
                override fun prepareIntent(spec: IntentSpec, selectedApp: AppEntry?) = Either.Left("unused")
                override fun launch(plan: SystemLaunch, dispatch: PhoneTasks.SystemDispatch) = SysResult(false, "unused")
                override fun notify(title: String, text: String) = SysResult(false, "unused")
                override fun clipboardSet(text: String) = SysResult(false, "unused")
                override fun clipboardGet() = SysResult(false, "unused")
                override fun calendarList(start: LocalDate, until: LocalDate, zone: ZoneId) = SysResult(false, "unused")
            }
        }, PhoneTasks(), ActionLog())

        try {
            val screenOut = core.call("screen", emptyMap())
            assertFalse(screenOut.isError)
            assertTrue(screenOut.text, screenOut.text.contains("phone-wechat-open-chat(contact)"))

            val failOut = core.call("run", mapOf("skill" to "phone-wechat-open-chat", "params" to mapOf("contact" to "张三")))
            assertTrue(failOut.isError)
            val json = Json.parse(failOut.text) as Map<*, *>
            assertEquals("not_found", json["outcome"])
            assertEquals("phone-wechat-open-chat", json["skill"])
            assertEquals(true, json["app_version_changed"])
            assertEquals(listOf("1. tap(搜索)", "2. type(<contact>)"), json["remaining_steps"])
            assertTrue((json["pitfalls"] as String).contains("下拉聊天列表"))
            assertTrue((json["recovery_hint"] as String).contains("save_procedure"))
        } finally {
            core.worker.shutdown()
        }
    }

    @Test
    fun remoteTrackerNudgesOnceAfterThreeActionsAndRemoveRulePrunesEmptyProfile() {
        val dir = java.nio.file.Files.createTempDirectory("phone-app-memory-remove").toFile()
        val appMemory = PhoneAppMemoryStore(dir)
        val pkg = "tv.danmaku.bili"
        appMemory.addPopupGuard(pkg, PhonePopupGuard(text = "暂不更新", label = "忽略升级"))
        appMemory.addShortcut(pkg, PhoneAppShortcut("search", "bilibili://search", "打开搜索"))
        appMemory.addQuirk(pkg, "首页顶部经常有广告弹窗")
        assertEquals(1, appMemory.list().size)

        assertTrue(appMemory.removeRule(pkg, "popup_guard", text = "暂不更新"))
        assertTrue(appMemory.get(pkg)!!.popupGuards.isEmpty())
        assertTrue(appMemory.removeRule(pkg, "shortcut", key = "search"))
        assertTrue(appMemory.get(pkg)!!.shortcuts.isEmpty())
        assertTrue(appMemory.removeRule(pkg, "quirk", key = "首页顶部经常有广告弹窗"))
        assertNull(appMemory.get(pkg))
        assertTrue(appMemory.list().isEmpty())

        val tasks = PhoneTasks()
        val owner = (tasks.begin() as PhoneTasks.Begin.Go).owner
        val tracker = RemoteTaskMemoryTracker()
        assertNull(tracker.recordAction(owner, "open", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner, "tap", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))
        val nudge = tracker.recordAction(owner, "type", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh")
        assertNotNull(nudge)
        assertTrue(nudge!!, nudge.contains(pkg) && nudge.contains("save_procedure"))
        // Never nudges twice in the same task.
        assertNull(tracker.recordAction(owner, "tap", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))

        // Respects learnsSkills=false and usedSkill=true.
        tasks.endTask()
        val owner2 = (tasks.begin() as PhoneTasks.Begin.Go).owner
        assertNull(tracker.recordAction(owner2, "open", pkg, usedSkill = false, learnsSkills = false, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner2, "tap", pkg, usedSkill = false, learnsSkills = false, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner2, "type", pkg, usedSkill = false, learnsSkills = false, ownPackage = "io.dsh"))

        tasks.endTask()
        val owner3 = (tasks.begin() as PhoneTasks.Begin.Go).owner
        assertNull(tracker.recordAction(owner3, "run", pkg, usedSkill = true, learnsSkills = true, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner3, "tap", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner3, "tap", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))
        assertNull(tracker.recordAction(owner3, "tap", pkg, usedSkill = false, learnsSkills = true, ownPackage = "io.dsh"))
    }
}
