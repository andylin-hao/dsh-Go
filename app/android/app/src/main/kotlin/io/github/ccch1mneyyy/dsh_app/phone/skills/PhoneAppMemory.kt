package io.github.ccch1mneyyy.dsh_app.phone.skills

import io.github.ccch1mneyyy.dsh_app.phone.Json
import io.github.ccch1mneyyy.dsh_app.phone.SensitiveWords
import io.github.ccch1mneyyy.dsh_app.phone.a11y.ElementKind
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PhoneSelector
import io.github.ccch1mneyyy.dsh_app.phone.runtime.PlanSelector
import io.github.ccch1mneyyy.dsh_app.phone.runtime.RuntimeFrame
import io.github.ccch1mneyyy.dsh_app.phone.runtime.SelectorResolution
import java.io.File
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.StandardOpenOption.WRITE
import java.util.Locale

/**
 * Layer 1 modular per-app memory: reusable popup dismissal guards, deep-link shortcuts, and
 * compact app quirks. Bounded per app and globally so memory never turns into prompt bloat.
 */
internal data class PhonePopupGuard(
    val text: String? = null,
    val desc: String? = null,
    val viewId: String? = null,
    val label: String? = null,
) {
    fun selector(): PlanSelector.Literal = PlanSelector.Literal(text = text, desc = desc, viewId = viewId)

    fun key(): String = listOf(text.orEmpty(), desc.orEmpty(), viewId.orEmpty()).joinToString("\u0000")

    fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>().apply {
        if (text != null) put("text", text)
        if (desc != null) put("desc", desc)
        if (viewId != null) put("view_id", viewId)
        if (label != null) put("label", label)
    }

    companion object {
        // Never allow a popup guard to match confirmation, payment, destructive, or permission buttons.
        private val FORBIDDEN_GUARD_TERMS = listOf(
            "确定", "确认", "允许", "同意", "授权", "支付", "付款", "转账", "购买", "提交", "发送",
            "删除", "卸载", "登录", "注册", "绑定", "继续", "开启", "立即", "下载", "安装", "更新",
            "ok", "confirm", "allow", "agree", "accept", "pay", "send", "submit", "delete", "remove",
            "uninstall", "login", "sign in", "continue", "enable", "install", "update", "buy",
        )

        private val SAFE_DISMISS_PREFIXES = listOf("暂不", "稍后", "以后", "下次", "跳过", "关闭", "不再", "取消", "not now", "skip", "later", "dismiss", "close")

        private fun isSensitive(text: String?, viewId: String? = null): Boolean =
            SensitiveWords.confirmHit(text, viewId) != null || SensitiveWords.secretHit(text, text, viewId) != null

        fun isSafe(guard: PhonePopupGuard): Boolean {
            if (guard.text == null && guard.desc == null && guard.viewId == null) return false
            val texts = listOfNotNull(guard.text, guard.desc, guard.label)
            for (raw in texts) {
                val clean = raw.trim()
                if (clean.isEmpty() || clean.length > 32) return false
                if (isSensitive(clean, guard.viewId)) return false
                val lower = clean.lowercase(Locale.ROOT)
                val safeDismiss = SAFE_DISMISS_PREFIXES.any { lower.startsWith(it) }
                if (!safeDismiss && FORBIDDEN_GUARD_TERMS.any { lower == it || (it.length >= 2 && lower.contains(it)) }) {
                    return false
                }
            }
            guard.viewId?.let { id ->
                if (id.isBlank() || id.length > 120 || id.any(Char::isWhitespace) || isSensitive(null, id)) return false
            }
            return true
        }

        fun fromMap(raw: Map<*, *>): PhonePopupGuard? {
            val text = (raw["text"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val desc = (raw["desc"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val viewId = (raw["view_id"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val label = (raw["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
            val guard = PhonePopupGuard(text, desc, viewId, label)
            return guard.takeIf(::isSafe)
        }
    }
}

internal data class PhoneAppShortcut(
    val name: String,
    val url: String,
    val description: String,
) {
    fun toMap(): Map<String, Any?> = linkedMapOf(
        "name" to name,
        "url" to url,
        "description" to description,
    )

    companion object {
        private val NAME_PATTERN = Regex("^[a-z0-9][a-z0-9_-]{0,39}$")

        fun fromMap(raw: Map<*, *>): PhoneAppShortcut? {
            val name = (raw["name"] as? String)?.trim()?.lowercase(Locale.ROOT) ?: return null
            val url = (raw["url"] as? String)?.trim() ?: return null
            val description = (raw["description"] as? String)?.trim() ?: ""
            if (!NAME_PATTERN.matches(name)) return null
            if (url.isEmpty() || url.length > 256 || !url.contains("://") || url.any(Char::isWhitespace)) return null
            if (SensitiveWords.secretHit(url, description, null) != null ||
                SensitiveWords.confirmHit(description, null) != null) return null
            return PhoneAppShortcut(name, url, description.take(80))
        }
    }
}

internal data class PhoneAppProfile(
    val packageName: String,
    val popupGuards: List<PhonePopupGuard> = emptyList(),
    val shortcuts: List<PhoneAppShortcut> = emptyList(),
    val quirks: List<String> = emptyList(),
    val updatedAt: Long = 0L,
) {
    fun isEmpty(): Boolean = popupGuards.isEmpty() && shortcuts.isEmpty() && quirks.isEmpty()

    fun toMap(): Map<String, Any?> = linkedMapOf(
        "package" to packageName,
        "popup_guards" to popupGuards.map { it.toMap() },
        "shortcuts" to shortcuts.map { it.toMap() },
        "quirks" to quirks,
        "updated_at" to updatedAt,
    )
}

/**
 * Atomic file-backed store for per-app Layer 1 profiles + fast popup-guard matcher + per-app
 * single-line hint builder for zero-bloat context injection.
 */
internal class PhoneAppMemoryStore(
    privateDir: File,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val file: Path = privateDir.toPath().toAbsolutePath().normalize().resolve("app-profiles.json")

    @Synchronized
    fun list(): List<PhoneAppProfile> = readAll().values.sortedByDescending { it.updatedAt }

    @Synchronized
    fun get(packageName: String): PhoneAppProfile? {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: return null
        return readAll()[pkg]
    }

    @Synchronized
    fun addPopupGuard(packageName: String, guard: PhonePopupGuard): PhoneAppProfile {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: invalidSkill("Invalid app package.")
        if (!PhonePopupGuard.isSafe(guard)) invalidSkill("Unsafe or invalid popup guard.")
        val all = readAll().toMutableMap()
        val prev = all[pkg] ?: PhoneAppProfile(pkg)
        val merged = (listOf(guard) + prev.popupGuards.filter { it.key() != guard.key() }).take(MAX_GUARDS_PER_APP)
        val next = prev.copy(popupGuards = merged, updatedAt = now())
        all[pkg] = next
        writeAll(all)
        return next
    }

    @Synchronized
    fun addShortcut(packageName: String, shortcut: PhoneAppShortcut): PhoneAppProfile {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: invalidSkill("Invalid app package.")
        val all = readAll().toMutableMap()
        val prev = all[pkg] ?: PhoneAppProfile(pkg)
        val merged = (listOf(shortcut) + prev.shortcuts.filter { it.name != shortcut.name }).take(MAX_SHORTCUTS_PER_APP)
        val next = prev.copy(shortcuts = merged, updatedAt = now())
        all[pkg] = next
        writeAll(all)
        return next
    }

    @Synchronized
    fun addQuirk(packageName: String, rawQuirk: String): PhoneAppProfile {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: invalidSkill("Invalid app package.")
        val cleaned = rawQuirk.replace(Regex("\\s+"), " ").trim().take(MAX_QUIRK_CHARS)
        if (cleaned.isEmpty() || SensitiveWords.secretHit(cleaned, cleaned, null) != null) {
            invalidSkill("Invalid or sensitive app quirk.")
        }
        val all = readAll().toMutableMap()
        val prev = all[pkg] ?: PhoneAppProfile(pkg)
        val merged = (listOf(cleaned) + prev.quirks.filter { it != cleaned }).take(MAX_QUIRKS_PER_APP)
        val next = prev.copy(quirks = merged, updatedAt = now())
        all[pkg] = next
        writeAll(all)
        return next
    }

    @Synchronized
    fun clearApp(packageName: String) {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: return
        val all = readAll().toMutableMap()
        if (all.remove(pkg) != null) writeAll(all)
    }

    @Synchronized
    fun removeRule(
        packageName: String,
        kind: String?,
        key: String? = null,
        text: String? = null,
        desc: String? = null,
        viewId: String? = null,
    ): Boolean {
        val pkg = PhoneTaskTrace.safePackage(packageName) ?: return false
        val all = readAll().toMutableMap()
        val prev = all[pkg] ?: return false
        if (kind.isNullOrBlank()) {
            all.remove(pkg)
            writeAll(all)
            return true
        }
        val next = when (kind) {
            "popup_guard" -> {
                val t = text?.trim()?.takeIf { it.isNotEmpty() }
                val d = desc?.trim()?.takeIf { it.isNotEmpty() }
                val v = viewId?.trim()?.takeIf { it.isNotEmpty() }
                if (t == null && d == null && v == null) return false
                prev.copy(popupGuards = prev.popupGuards.filterNot { it.text == t && it.desc == d && it.viewId == v })
            }
            "shortcut" -> {
                val target = key?.trim().orEmpty()
                if (target.isEmpty()) return false
                prev.copy(shortcuts = prev.shortcuts.filterNot { it.name == target })
            }
            "quirk" -> {
                val target = key?.trim().orEmpty()
                if (target.isEmpty()) return false
                prev.copy(quirks = prev.quirks.filterNot { it == target })
            }
            else -> return false
        }
        if (next == prev) return false
        if (next.isEmpty()) {
            all.remove(pkg)
        } else {
            all[pkg] = next.copy(updatedAt = now())
        }
        writeAll(all)
        return true
    }

    /**
     * Checks whether the current screen shows an unobstructed safe popup dismiss button (app-specific
     * guards first, then conservative built-in non-destructive defaults). Returns a literal selector
     * only when a single clickable/tappable element matches cleanly.
     */
    fun matchPopupGuard(frame: RuntimeFrame): PlanSelector.Literal? {
        val pkg = frame.snapshot.packageName?.let(PhoneTaskTrace::safePackage)
        val appGuards = if (pkg != null) get(pkg)?.popupGuards.orEmpty() else emptyList()
        for (guard in appGuards + DEFAULT_POPUP_GUARDS) {
            val selector = guard.selector()
            val found = PhoneSelector.resolve(selector, frame.formatted)
            if (found is SelectorResolution.Found && found.element.kind == ElementKind.ITEM && found.element.clickable) {
                return found.resolved
            }
        }
        return null
    }

    private fun readAll(): Map<String, PhoneAppProfile> {
        if (!Files.exists(file, NOFOLLOW_LINKS)) return emptyMap()
        val raw = runCatching {
            Files.newInputStream(file, NOFOLLOW_LINKS).bufferedReader().use { it.readText() }
        }.getOrNull()?.takeIf { it.isNotBlank() } ?: return emptyMap()
        val parsed = runCatching { Json.parseStrict(raw, maxDepth = 10) }.getOrNull() as? Map<*, *> ?: return emptyMap()
        val entries = parsed["apps"] as? List<*> ?: return emptyMap()
        val out = linkedMapOf<String, PhoneAppProfile>()
        for (item in entries) {
            val row = item as? Map<*, *> ?: continue
            val pkg = (row["package"] as? String)?.let(PhoneTaskTrace::safePackage) ?: continue
            val guards = (row["popup_guards"] as? List<*>)
                ?.mapNotNull { (it as? Map<*, *>)?.let(PhonePopupGuard::fromMap) }
                ?.take(MAX_GUARDS_PER_APP)
                .orEmpty()
            val shortcuts = (row["shortcuts"] as? List<*>)
                ?.mapNotNull { (it as? Map<*, *>)?.let(PhoneAppShortcut::fromMap) }
                ?.take(MAX_SHORTCUTS_PER_APP)
                .orEmpty()
            val quirks = (row["quirks"] as? List<*>)
                ?.mapNotNull {
                    (it as? String)?.trim()
                        ?.takeIf { q -> q.isNotEmpty() && SensitiveWords.secretHit(q, q, null) == null }
                        ?.take(MAX_QUIRK_CHARS)
                }
                ?.take(MAX_QUIRKS_PER_APP)
                .orEmpty()
            val updatedAt = (row["updated_at"] as? Number)?.toLong() ?: 0L
            val profile = PhoneAppProfile(pkg, guards, shortcuts, quirks, updatedAt)
            if (!profile.isEmpty()) out[pkg] = profile
        }
        return out
    }

    private fun writeAll(all: Map<String, PhoneAppProfile>) {
        val dir = file.parent
        if (!Files.exists(dir, NOFOLLOW_LINKS)) Files.createDirectories(dir)
        val trimmed = all.values.filterNot { it.isEmpty() }
            .sortedByDescending { it.updatedAt }
            .take(MAX_APPS)
        val payload = Json.write(linkedMapOf("version" to 1, "apps" to trimmed.map { it.toMap() }))
        val temp = Files.createTempFile(dir, ".app-profiles-", ".tmp")
        try {
            FileChannel.open(temp, WRITE, NOFOLLOW_LINKS).use { ch ->
                val bytes = ByteBuffer.wrap(payload.toByteArray(Charsets.UTF_8))
                while (bytes.hasRemaining()) ch.write(bytes)
                ch.force(true)
            }
            Files.move(temp, file, ATOMIC_MOVE, REPLACE_EXISTING)
        } finally {
            Files.deleteIfExists(temp)
        }
    }

    companion object {
        const val MAX_APPS = 40
        const val MAX_GUARDS_PER_APP = 6
        const val MAX_SHORTCUTS_PER_APP = 4
        const val MAX_QUIRKS_PER_APP = 4
        const val MAX_QUIRK_CHARS = 80
        const val MAX_HINTS_PER_APP = 5

        /** Conservative non-destructive defaults for splash ads / update nags during skill replay. */
        val DEFAULT_POPUP_GUARDS: List<PhonePopupGuard> = listOf(
            PhonePopupGuard(text = "跳过", label = "跳过广告"),
            PhonePopupGuard(text = "跳过广告", label = "跳过广告"),
            PhonePopupGuard(desc = "跳过广告", label = "跳过广告"),
            PhonePopupGuard(text = "稍后再说", label = "稍后再说"),
            PhonePopupGuard(text = "以后再说", label = "以后再说"),
            PhonePopupGuard(text = "暂不更新", label = "暂不更新"),
            PhonePopupGuard(text = "下次再说", label = "下次再说"),
            PhonePopupGuard(text = "Skip", label = "Skip"),
            PhonePopupGuard(text = "Not now", label = "Not now"),
        )

        /**
         * Builds a compact per-package context hint map (1–2 lines per app, zero cross-app bloat)
         * from enabled skills + Layer 1 AppProfiles.
         */
        fun buildHints(skills: List<PhoneSkillSaved>, profiles: List<PhoneAppProfile>): Map<String, String> {
            val skillsByApp = linkedMapOf<String, MutableList<PhoneSkillSaved>>()
            for (skill in skills) {
                if (skill.status.state == "suspended") continue
                for (app in skill.document.apps) {
                    skillsByApp.getOrPut(app) { mutableListOf() } += skill
                }
            }
            val profilesByApp = profiles.associateBy { it.packageName }
            val allApps = skillsByApp.keys + profilesByApp.keys
            val out = linkedMapOf<String, String>()
            for (pkg in allApps) {
                val appSkills = skillsByApp[pkg].orEmpty()
                    .sortedWith(
                        compareBy<PhoneSkillSaved>(
                            { if (it.script != null) 0 else 1 },
                            { if (it.status.state == "active") 0 else 1 },
                            { if (it.status.needsRelearn) 1 else 0 },
                            { -it.status.uses },
                            { -it.updatedAt },
                            { it.document.name },
                        ),
                    )
                    .take(MAX_HINTS_PER_APP)
                val profile = profilesByApp[pkg]
                val lines = mutableListOf<String>()
                if (appSkills.isNotEmpty()) {
                    val items = appSkills.joinToString("，") { s ->
                        val params = s.scriptParameterNames()
                        val sig = if (params.isEmpty()) s.document.name else "${s.document.name}(${params.joinToString(",")})"
                        val tags = buildString {
                            if (s.script != null) append("可run")
                            if (s.status.state == "trial") {
                                if (isNotEmpty()) append("/")
                                append("试用")
                            }
                            if (s.status.needsRelearn) {
                                if (isNotEmpty()) append("/")
                                append("需核对")
                            }
                        }
                        if (tags.isEmpty()) "$sig「${s.document.display}」" else "$sig「${s.document.display}」[$tags]"
                    }
                    // l10n:keep agent per-app skill hint
                    lines += "[当前应用可用技能($pkg): $items — 有[可run]的直接用 run(skill, params) 一步执行]"
                }
                if (profile != null && profile.shortcuts.isNotEmpty()) {
                    val sc = profile.shortcuts.take(2).joinToString("，") { "${it.name}:${it.url}" }
                    // l10n:keep agent per-app shortcut hint
                    lines += "[应用快捷入口: $sc]"
                }
                if (profile != null && profile.quirks.isNotEmpty()) {
                    val qs = profile.quirks.take(2).joinToString("；")
                    // l10n:keep agent per-app quirk hint
                    lines += "[应用注意点: $qs]"
                }
                if (lines.isNotEmpty()) out[pkg] = lines.joinToString("\n")
            }
            return out
        }
    }
}
