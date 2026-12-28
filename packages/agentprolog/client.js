window.__ModuleLoader__.load({
  id: "@agentprolog/dsh",
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;
    var React = require("react");
    var h = React.createElement;
    var useState = React.useState;
    var useEffect = React.useEffect;
    var useMemo = React.useMemo;

    var NAMESPACE = "agentprolog";
    var BUDGET_FIELDS = [
      { key: "maxRecursionDepth", label: "Max recursion depth", hint: "Symbolic-recursive decomposition ceiling (>= 1).", integer: true },
      { key: "maxIterations", label: "Max iterations", hint: "Prolog-RLM loop iteration ceiling.", integer: true },
      { key: "maxModelCalls", label: "Max model calls", hint: "Aggregate model-call ceiling per turn.", integer: true },
      { key: "maxToolCalls", label: "Max tool calls", hint: "Aggregate tool-call ceiling per turn.", integer: true },
      { key: "maxTotalTokens", label: "Max total tokens", hint: "Aggregate token budget per turn.", integer: true },
      { key: "timeLimit", label: "Time limit (seconds)", hint: "Whole-turn wall-clock ceiling in seconds.", integer: false },
    ];
    var MODES = ["direct", "symbolic", "symbolic-recursive"];

    function createStore(initial) {
      var state = initial;
      var listeners = new Set();
      return {
        getSnapshot: function () { return state; },
        subscribe: function (listener) {
          listeners.add(listener);
          return function () { listeners.delete(listener); };
        },
        set: function (updater) {
          state = typeof updater === "function" ? updater(state) : updater;
          for (var listener of Array.from(listeners)) listener();
        },
      };
    }

    function messageOf(error) {
      if (error && typeof error === "object" && typeof error.message === "string") return error.message;
      return String(error);
    }

    function formatNumber(value) {
      if (typeof value !== "number" || !Number.isFinite(value)) return "";
      return String(value);
    }

    function formatTokens(value) {
      if (typeof value !== "number" || !Number.isFinite(value)) return "?";
      if (value >= 1000000) return (value / 1000000).toFixed(1) + "M";
      if (value >= 1000) return (value / 1000).toFixed(value >= 10000 ? 0 : 1) + "k";
      return String(Math.round(value));
    }

    function createController(ctx) {
      var budgetScope = ctx.settingsScope ? ctx.settingsScope.bind({ namespace: NAMESPACE }) : undefined;
      var store = createStore({
        loading: true,
        error: null,
        runtime: null,
        budgets: {},
        skills: [],
        roots: [],
        sessions: {},
        providerCache: {},
        updatedAt: null,
        scope: budgetScope ? budgetScope.getSnapshot() : null,
        action: { kind: "idle", message: "", error: null },
        saving: false,
      });
      var disposed = false;

      function applyState(nextState, extra) {
        if (disposed || !nextState || typeof nextState !== "object") return;
        store.set(function (prev) {
          return Object.assign({}, prev, {
            loading: false,
            error: null,
            runtime: nextState.runtime || prev.runtime,
            budgets: nextState.budgets || prev.budgets,
            skills: Array.isArray(nextState.skills) ? nextState.skills : prev.skills,
            roots: Array.isArray(nextState.roots) ? nextState.roots : prev.roots,
            sessions: nextState.sessions && typeof nextState.sessions === "object" ? nextState.sessions : prev.sessions,
            providerCache: nextState.providerCache && typeof nextState.providerCache === "object" ? nextState.providerCache : prev.providerCache,
            updatedAt: nextState.updated_at || prev.updatedAt,
          }, extra || {});
        });
      }

      function refresh() {
        return fetch("/agentprolog/state", { headers: { accept: "application/json" } })
          .then(function (response) {
            return response.json().then(function (data) {
              if (!response.ok || !data || data.ok !== true) {
                var detail = data && data.error && data.error.message ? data.error.message : "HTTP " + response.status;
                throw new Error(detail);
              }
              applyState(data.state);
            });
          })
          .catch(function (error) {
            if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { loading: false, error: messageOf(error) }); });
          });
      }

      function post(path, body) {
        return fetch(path, {
          method: "POST",
          headers: { "content-type": "application/json", accept: "application/json" },
          body: JSON.stringify(body || {}),
        }).then(function (response) {
          return response.json().then(function (data) {
            if (!response.ok || !data || data.ok !== true) {
              var detail = data && data.error && data.error.message ? data.error.message : "HTTP " + response.status;
              throw new Error(detail);
            }
            return data;
          });
        });
      }

      function setAction(action) {
        if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { action: action }); });
      }

      function runSkillAction(path, body, label) {
        setAction({ kind: "loading", message: label + "…", error: null });
        return post(path, body).then(function (data) {
          applyState(data.state, { action: { kind: "ok", message: label + " complete", error: null } });
          return true;
        }).catch(function (error) {
          setAction({ kind: "error", message: "", error: messageOf(error) });
          return false;
        });
      }

      function saveBudgets(edits) {
        if (!budgetScope) {
          setAction({ kind: "error", message: "", error: "AgentProlog settings namespace is unavailable" });
          return Promise.resolve(false);
        }
        if (edits.length === 0) {
          setAction({ kind: "idle", message: "", error: null });
          return Promise.resolve(true);
        }
        if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { saving: true, action: { kind: "loading", message: "Saving budgets…", error: null } }); });
        var chain = Promise.resolve();
        edits.forEach(function (edit) {
          chain = chain.then(function () {
            if (edit.value === null) return budgetScope.unset(edit.field);
            return budgetScope.set(edit.field, edit.value);
          });
        });
        return chain.then(function () {
          if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { saving: false, action: { kind: "ok", message: "Budgets saved", error: null } }); });
          return refresh().then(function () { return true; });
        }).catch(function (error) {
          if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { saving: false, action: { kind: "error", message: "", error: messageOf(error) } }); });
          return false;
        });
      }

      function resetBudget(field) {
        if (!budgetScope) return Promise.resolve(false);
        return budgetScope.unset(field).then(function () {
          return refresh().then(function () { return true; });
        }).catch(function (error) {
          setAction({ kind: "error", message: "", error: messageOf(error) });
          return false;
        });
      }

      var offScope;
      if (budgetScope) {
        offScope = budgetScope.subscribe(function () {
          if (!disposed) store.set(function (prev) { return Object.assign({}, prev, { scope: budgetScope.getSnapshot() }); });
        });
      }
      void refresh();

      return {
        store: store,
        refresh: refresh,
        saveBudgets: saveBudgets,
        resetBudget: resetBudget,
        loadDir: function (path) { return runSkillAction("/agentprolog/skills/load-dir", { path: path }, "Loading skill directory"); },
        loadGit: function (url, ref) { return runSkillAction("/agentprolog/skills/load-git", { url: url, ref: ref || undefined }, "Cloning skill repository"); },
        loadUrl: function (url, name) { return runSkillAction("/agentprolog/skills/load-url", { url: url, name: name || undefined }, "Fetching skill URL"); },
        resetSkills: function () { return runSkillAction("/agentprolog/skills/reset", {}, "Resetting skills"); },
        dispose: function () {
          disposed = true;
          if (offScope) offScope();
        },
      };
    }

    var colors = {
      text: "var(--dsw-alias-label-primary, #111)",
      secondary: "var(--dsw-alias-label-secondary, #555)",
      tertiary: "var(--dsw-alias-label-tertiary, #777)",
      border: "var(--dsw-alias-border-l2, #ddd)",
      panel: "var(--dsw-alias-bg-layer-1, #fff)",
      input: "var(--dsw-alias-bg-base, #fff)",
      accent: "var(--dsw-alias-state-business-primary, #2563eb)",
      ok: "var(--dsw-alias-state-success-primary, #15803d)",
      error: "var(--dsw-alias-state-error-primary, #b91c1c)",
    };

    var inputStyle = {
      boxSizing: "border-box",
      height: "32px",
      border: "1px solid " + colors.border,
      borderRadius: "6px",
      background: colors.input,
      color: colors.text,
      padding: "0 8px",
      font: "inherit",
      minWidth: "0",
    };

    var buttonStyle = {
      boxSizing: "border-box",
      height: "32px",
      border: "1px solid " + colors.border,
      borderRadius: "6px",
      background: colors.panel,
      color: colors.text,
      padding: "0 10px",
      font: "inherit",
      cursor: "pointer",
    };

    function cardStyle() {
      return {
        border: "1px solid " + colors.border,
        borderRadius: "10px",
        padding: "14px",
        marginBottom: "14px",
        background: colors.panel,
      };
    }

    function headingStyle() {
      return { fontSize: "14px", fontWeight: 600, color: colors.text, margin: "0 0 8px" };
    }

    function hintStyle() {
      return { fontSize: "12px", color: colors.tertiary, margin: 0 };
    }

    function errorStyle() {
      return { fontSize: "12px", color: colors.error, marginTop: "8px" };
    }

    function okStyle() {
      return { fontSize: "12px", color: colors.ok, marginTop: "8px" };
    }

    function parseBudgetInput(field, raw) {
      var text = String(raw === undefined ? "" : raw).trim();
      if (text === "") return { value: null };
      var value = Number(text);
      if (!Number.isFinite(value)) return { error: field.label + " must be a number" };
      if (field.integer && (!Number.isSafeInteger(value) || value < 1)) return { error: field.label + " must be a positive integer" };
      if (!field.integer && value <= 0) return { error: field.label + " must be greater than zero" };
      return { value: value };
    }

    function MeterBar(props) {
      var percent = props.percent;
      if (typeof percent !== "number" || !Number.isFinite(percent)) return null;
      var clamped = Math.max(0, Math.min(100, percent));
      var fill = clamped >= 90 ? colors.error : clamped >= 70 ? "var(--dsw-alias-state-warn-primary, #b45309)" : colors.accent;
      return h("div", {
        style: { height: "4px", borderRadius: "999px", background: "var(--dsw-alias-interactive-bg-hover, #e5e7eb)", overflow: "hidden", marginTop: "6px", minWidth: "80px" },
        role: "progressbar",
        "aria-valuemin": 0,
        "aria-valuemax": 100,
        "aria-valuenow": Math.round(clamped),
      }, h("div", { style: { height: "100%", width: clamped + "%", background: fill, transition: "width .2s" } }));
    }

    function AgentPrologSection(props) {
      var useApp = props.useApp;
      var state = useApp(function (snapshot) { return snapshot; });
      var draftsState = useState({});
      var drafts = draftsState[0];
      var setDrafts = draftsState[1];
      var dirtyState = useState({});
      var dirty = dirtyState[0];
      var setDirty = dirtyState[1];
      var dirState = useState("");
      var dir = dirState[0];
      var setDir = dirState[1];
      var gitState = useState("");
      var git = gitState[0];
      var setGit = gitState[1];
      var urlState = useState("");
      var url = urlState[0];
      var setUrl = urlState[1];
      var nameState = useState("");
      var skillName = nameState[0];
      var setSkillName = nameState[1];

      useEffect(function () {
        props.refresh();
        var timer = setInterval(function () { props.refresh(); }, 3000);
        return function () { clearInterval(timer); };
      }, [props.refresh]);

      var scope = state.scope;
      var scopeReady = scope && scope.status === "ready" && scope.value && typeof scope.value === "object" ? scope.value : null;
      var userLayer = scope && scope.user && typeof scope.user === "object" ? scope.user : {};
      var baseLayer = scope && scope.base && typeof scope.base === "object" ? scope.base : {};
      var effective = scopeReady || state.budgets || {};

      function displayValue(field) {
        if (Object.prototype.hasOwnProperty.call(drafts, field)) return drafts[field];
        return formatNumber(effective[field]);
      }
      function editField(field, value) {
        setDrafts(function (prev) { return Object.assign({}, prev, { [field]: value }); });
        setDirty(function (prev) { return Object.assign({}, prev, { [field]: true }); });
      }
      function clearFieldDraft(field) {
        setDrafts(function (prev) { var next = Object.assign({}, prev); delete next[field]; return next; });
        setDirty(function (prev) { var next = Object.assign({}, prev); delete next[field]; return next; });
      }
      function save() {
        var edits = [];
        for (var i = 0; i < BUDGET_FIELDS.length; i += 1) {
          var field = BUDGET_FIELDS[i];
          if (!dirty[field.key]) continue;
          var parsed = parseBudgetInput(field, displayValue(field.key));
          if (parsed.error) {
            props.setAction({ kind: "error", message: "", error: parsed.error });
            return;
          }
          edits.push({ field: field.key, value: parsed.value });
        }
        props.saveBudgets(edits).then(function (ok) {
          if (ok) {
            setDrafts({});
            setDirty({});
          }
        });
      }
      function resetField(field) {
        clearFieldDraft(field);
        props.resetBudget(field);
      }
      function submitDir() {
        var value = dir.trim();
        if (!value) return;
        props.loadDir(value).then(function (ok) { if (ok) setDir(""); });
      }
      function submitGit() {
        var value = git.trim();
        if (!value) return;
        props.loadGit(value).then(function (ok) { if (ok) setGit(""); });
      }
      function submitUrl() {
        var value = url.trim();
        if (!value) return;
        props.loadUrl(value, skillName.trim()).then(function (ok) { if (ok) { setUrl(""); setSkillName(""); } });
      }

      var sessions = Object.values(state.sessions || {});
      var providerCache = state.providerCache && typeof state.providerCache === "object" ? state.providerCache : {};
      var providerRows = Object.keys(providerCache).map(function (key) { return providerCache[key]; }).filter(function (row) { return row && typeof row === "object"; });
      var runtime = state.runtime || {};
      var capabilities = runtime.capabilities && typeof runtime.capabilities === "object"
        ? Object.keys(runtime.capabilities).filter(function (key) { return runtime.capabilities[key] === true; }).join(", ")
        : "";

      return h("div", { style: { color: colors.text, maxWidth: "860px" } },
        h("h2", { style: { fontSize: "18px", margin: "0 0 4px" } }, "AgentProlog"),
        h("p", { style: hintStyle() }, "Prolog-RLM runtime controls, budgets, context meters, provider cache hits, and skill sources. Changes are live."),
        state.error ? h("div", { style: errorStyle() }, "State error: " + state.error) : null,
        state.action && state.action.kind === "error" ? h("div", { style: errorStyle() }, state.action.error) : null,
        state.action && state.action.kind === "ok" ? h("div", { style: okStyle() }, state.action.message) : null,

        h("div", { style: Object.assign({}, cardStyle(), { marginTop: "14px" }) },
          h("h3", { style: headingStyle() }, "Runtime"),
          h("div", { style: { fontSize: "13px", lineHeight: "20px", color: colors.secondary } },
            h("div", null, "Runtime: ", h("strong", { style: { color: colors.text } }, runtime.runtime || "unknown"),
              " · protocol v", String(runtime.protocol_version === undefined ? "?" : runtime.protocol_version),
              " · default mode ", h("strong", { style: { color: colors.text } }, runtime.default_mode || "direct")),
            h("div", null, "Capabilities: ", capabilities || "none advertised"),
            h("div", null, "Modes: ", (runtime.modes || MODES).join(" / "))
          )
        ),

        h("div", { style: cardStyle() },
          h("h3", { style: headingStyle() }, "Budgets"),
          h("p", { style: hintStyle() }, "Prolog-RLM per-turn ceilings. Empty fields inherit the composition defaults."),
          !scope || scope.status === "unavailable"
            ? h("div", { style: errorStyle() }, "The agentprolog settings namespace is not served by this Host.")
            : null,
          scope && scope.mode === "memory" ? h("div", { style: errorStyle() }, "Remote browser: settings are process-local and not persisted to the Host.") : null,
          h("div", { style: { display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(220px, 1fr))", gap: "10px", marginTop: "10px" } },
            BUDGET_FIELDS.map(function (field) {
              var overridden = Object.prototype.hasOwnProperty.call(userLayer, field.key);
              return h("label", { key: field.key, style: { display: "flex", flexDirection: "column", gap: "4px", fontSize: "13px" } },
                h("span", { style: { display: "flex", justifyContent: "space-between", alignItems: "center", gap: "6px" } },
                  h("span", null, field.label),
                  overridden ? h("span", { style: { fontSize: "11px", color: colors.accent } }, "overridden") : null
                ),
                h("div", { style: { display: "flex", gap: "6px" } },
                  h("input", {
                    type: "number",
                    min: field.integer ? 1 : 0.001,
                    step: field.integer ? 1 : "any",
                    value: displayValue(field.key),
                    placeholder: formatNumber(baseLayer[field.key]) || "default",
                    style: Object.assign({}, inputStyle, { flex: 1 }),
                    onChange: function (event) { editField(field.key, event.target.value); },
                  }),
                  overridden ? h("button", {
                    type: "button",
                    style: buttonStyle,
                    title: "Reset to composition default",
                    onClick: function () { resetField(field.key); },
                  }, "Reset") : null
                ),
                h("span", { style: { fontSize: "11px", color: colors.tertiary } }, field.hint)
              );
            })
          ),
          h("div", { style: { display: "flex", gap: "8px", marginTop: "12px", alignItems: "center" } },
            h("button", {
              type: "button",
              style: Object.assign({}, buttonStyle, { background: colors.accent, borderColor: colors.accent, color: "#fff" }),
              disabled: state.saving || Object.keys(dirty).length === 0,
              onClick: save,
            }, state.saving ? "Saving…" : "Save budgets"),
            h("button", {
              type: "button",
              style: buttonStyle,
              disabled: state.saving || Object.keys(dirty).length === 0,
              onClick: function () { setDrafts({}); setDirty({}); },
            }, "Discard")
          )
        ),

        h("div", { style: cardStyle() },
          h("h3", { style: headingStyle() }, "Context meters"),
          sessions.length === 0
            ? h("p", { style: hintStyle() }, "No active session yet. Start a turn to populate the Prolog-RLM context ledger.")
            : h("div", { style: { display: "grid", gap: "10px" } },
                sessions.map(function (session) {
                  var context = session.context;
                  var usage = session.usage || {};
                  var tokens = context ? context.tokens : undefined;
                  var limit = context ? context.limit : undefined;
                  var percent = context ? context.percent : undefined;
                  return h("div", { key: session.sessionId, style: { border: "1px solid " + colors.border, borderRadius: "8px", padding: "10px" } },
                    h("div", { style: { display: "flex", justifyContent: "space-between", gap: "8px", fontSize: "13px" } },
                      h("strong", { style: { color: colors.text, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" } }, session.sessionId),
                      h("span", { style: { color: colors.secondary } }, session.mode + (session.busy ? " · running" : "")),
                    ),
                    h("div", { style: { fontSize: "12px", color: colors.secondary, marginTop: "4px" } },
                      tokens === undefined || limit === undefined
                        ? "Context ledger pending next turn"
                        : "Context ~" + formatTokens(tokens) + " / " + formatTokens(limit) + " (" + String(percent) + "%)" +
                          (context && context.pressure ? " · pressure" : "") +
                          (context && context.remaining !== undefined ? " · " + formatTokens(context.remaining) + " left" : "")
                    ),
                    h(MeterBar, { percent: percent }),
                    h("div", { style: { fontSize: "11px", color: colors.tertiary, marginTop: "4px" } },
                      "Turns " + String(session.turns || 0) +
                      (usage.inputTokens !== undefined || usage.outputTokens !== undefined
                        ? " · in " + formatTokens(usage.inputTokens || 0) + " · out " + formatTokens(usage.outputTokens || 0)
                        : "") +
                      (usage.cacheReadTokens !== undefined ? " · cache hits " + formatTokens(usage.cacheReadTokens) : "") +
                      (usage.cacheWriteTokens !== undefined && usage.cacheWriteTokens > 0 ? " · cache writes " + formatTokens(usage.cacheWriteTokens) : "") +
                      (session.provider ? " · " + session.provider + (session.model ? "/" + session.model : "") : "") +
                      (session.lastError ? " · last error: " + session.lastError : "")
                    )
                  );
                })
              )
        ),

        h("div", { style: cardStyle() },
          h("h3", { style: headingStyle() }, "Provider cache hits"),
          h("p", { style: hintStyle() }, "Cumulative prompt cache reads (hits) and writes reported per Prolog-RLM provider. Hit rate is cache reads divided by total billed input (uncached + cache read + cache write)."),
          providerRows.length === 0
            ? h("p", { style: Object.assign({}, hintStyle(), { marginTop: "10px" }) }, "No provider cache telemetry yet. Start a turn to populate provider accounting.")
            : h("div", { style: { overflowX: "auto", marginTop: "10px" } },
                h("table", { style: { width: "100%", borderCollapse: "collapse", fontSize: "12px" } },
                  h("thead", null,
                    h("tr", null,
                      ["Provider", "Turns", "Cache hits", "Cache writes", "Hit rate", "Uncached in", "Out"].map(function (label) {
                        return h("th", {
                          key: label,
                          style: { textAlign: "left", padding: "4px 6px", color: colors.tertiary, fontWeight: 500, borderBottom: "1px solid " + colors.border },
                        }, label);
                      })
                    )
                  ),
                  h("tbody", null,
                    providerRows.map(function (stats) {
                      return h("tr", { key: stats.provider },
                        h("td", { style: { padding: "4px 6px", color: colors.text } }, String(stats.provider || "unknown")),
                        h("td", { style: { padding: "4px 6px", color: colors.secondary } }, String(stats.turns || 0)),
                        h("td", { style: { padding: "4px 6px", color: colors.text } }, formatTokens(stats.cacheReadTokens || 0)),
                        h("td", { style: { padding: "4px 6px", color: colors.secondary } }, formatTokens(stats.cacheWriteTokens || 0)),
                        h("td", { style: { padding: "4px 6px", color: colors.secondary } }, String(stats.cacheHitPercent || 0) + "%"),
                        h("td", { style: { padding: "4px 6px", color: colors.secondary } }, formatTokens(stats.inputTokens || 0)),
                        h("td", { style: { padding: "4px 6px", color: colors.secondary } }, formatTokens(stats.outputTokens || 0))
                      );
                    })
                  )
                )
              )
        ),

        h("div", { style: cardStyle() },
          h("h3", { style: headingStyle() }, "Skills"),
          h("p", { style: hintStyle() }, "Load Prolog-RLM SKILL.md packages from a local directory, a git repository URL, or a raw SKILL.md URL. Loaded skills are prompt-only and grant no execution authority."),
          h("div", { style: { display: "flex", flexDirection: "column", gap: "8px", marginTop: "10px" } },
            h("div", { style: { display: "flex", gap: "8px" } },
              h("input", {
                type: "text",
                value: dir,
                placeholder: "/path/to/skills (or ~/skills)",
                style: Object.assign({}, inputStyle, { flex: 1 }),
                onChange: function (event) { setDir(event.target.value); },
              }),
              h("button", { type: "button", style: buttonStyle, disabled: !dir.trim() || (state.action && state.action.kind === "loading"), onClick: submitDir }, "Load from directory")
            ),
            h("div", { style: { display: "flex", gap: "8px" } },
              h("input", {
                type: "text",
                value: git,
                placeholder: "https://git.example/repo.git or git@host:org/repo.git",
                style: Object.assign({}, inputStyle, { flex: 1 }),
                onChange: function (event) { setGit(event.target.value); },
              }),
              h("button", { type: "button", style: buttonStyle, disabled: !git.trim() || (state.action && state.action.kind === "loading"), onClick: submitGit }, "Load from git URL")
            ),
            h("div", { style: { display: "flex", gap: "8px" } },
              h("input", {
                type: "text",
                value: url,
                placeholder: "https://example.com/path/SKILL.md",
                style: Object.assign({}, inputStyle, { flex: 2 }),
                onChange: function (event) { setUrl(event.target.value); },
              }),
              h("input", {
                type: "text",
                value: skillName,
                placeholder: "optional name",
                style: Object.assign({}, inputStyle, { flex: 1 }),
                onChange: function (event) { setSkillName(event.target.value); },
              }),
              h("button", { type: "button", style: buttonStyle, disabled: !url.trim() || (state.action && state.action.kind === "loading"), onClick: submitUrl }, "Load from URL")
            ),
            h("div", { style: { display: "flex", justifyContent: "space-between", alignItems: "center", marginTop: "4px" } },
              h("span", { style: hintStyle() }, "Loaded catalog: " + String((state.skills || []).length) + " skill(s), " + String((state.roots || []).length) + " external root(s)"),
              h("button", { type: "button", style: buttonStyle, disabled: state.action && state.action.kind === "loading", onClick: function () { props.resetSkills(); } }, "Reset to core skills")
            )
          ),
          state.action && state.action.kind === "loading" ? h("div", { style: { fontSize: "12px", color: colors.secondary, marginTop: "8px" } }, state.action.message) : null,
          (state.skills || []).length === 0
            ? h("p", { style: Object.assign({}, hintStyle(), { marginTop: "10px" }) }, "No skills loaded.")
            : h("ul", { style: { listStyle: "none", padding: 0, margin: "10px 0 0", display: "grid", gap: "6px" } },
                state.skills.map(function (skill) {
                  return h("li", { key: skill.name, style: { borderTop: "1px solid " + colors.border, paddingTop: "6px", fontSize: "12px" } },
                    h("strong", { style: { color: colors.text } }, skill.name),
                    skill.description ? h("span", { style: { color: colors.secondary } }, " — " + skill.description) : null
                  );
                })
              ),
          (state.roots || []).length > 0
            ? h("div", { style: { marginTop: "10px", fontSize: "11px", color: colors.tertiary } },
                (state.roots || []).map(function (root) { return h("div", { key: root.path }, root.source + ": " + root.path); })
              )
            : null
        )
      );
    }

    function ContextDock(props) {
      var session = props.session;
      var sessionId = props.sessionId;
      var runtime = props.useApp(function (snapshot) { return snapshot.sessions && snapshot.sessions[sessionId] ? snapshot.sessions[sessionId] : null; });
      var pressure = typeof props.useProjection === "function" ? props.useProjection("contextPressure") : undefined;
      var running = Boolean(session && session.running);
      useEffect(function () {
        props.refresh();
        var timer = setInterval(function () { props.refresh(); }, 2500);
        return function () { clearInterval(timer); };
      }, [sessionId, props.refresh]);
      useEffect(function () { props.refresh(); }, [running, sessionId, props.refresh]);

      var context = runtime && runtime.context ? runtime.context : null;
      var tokens = context ? context.tokens : (pressure && (pressure.projectedTokens !== undefined ? pressure.projectedTokens : pressure.pressureTokens));
      var limit = context ? context.limit : (pressure && pressure.contextWindow);
      var percent = context ? context.percent : (typeof tokens === "number" && typeof limit === "number" && limit > 0 ? Math.min(100, Math.round(tokens * 100 / limit)) : undefined);
      var usage = runtime && runtime.usage ? runtime.usage : null;
      var mode = runtime && runtime.mode ? runtime.mode : "direct";
      var budgets = runtime && runtime.budgets ? runtime.budgets : {};
      var budgetText = budgets.maxTotalTokens !== undefined ? "budget " + formatTokens(budgets.maxTotalTokens) : "";

      return h("div", {
        style: {
          display: "flex", alignItems: "center", gap: "8px", flexWrap: "wrap",
          fontSize: "12px", color: colors.secondary, padding: "2px 4px", width: "100%",
        },
        title: "Prolog-RLM context occupancy and per-turn budget",
      },
        h("span", { style: { color: colors.accent, fontWeight: 600 } }, "Prolog-RLM"),
        h("span", { style: { color: colors.tertiary } }, mode),
        h("span", { style: { display: "inline-flex", alignItems: "center", gap: "6px" } },
          h("span", null, tokens === undefined || limit === undefined
            ? "ctx —"
            : "ctx ~" + formatTokens(tokens) + " / " + formatTokens(limit) + " (" + String(percent) + "%)"),
          h(MeterBar, { percent: percent })
        ),
        usage && (usage.inputTokens !== undefined || usage.outputTokens !== undefined)
          ? h("span", { style: { color: colors.tertiary } }, "in " + formatTokens(usage.inputTokens || 0) + " · out " + formatTokens(usage.outputTokens || 0))
          : null,
        usage && usage.cacheReadTokens !== undefined
          ? h("span", { style: { color: colors.tertiary } }, "cache hits " + formatTokens(usage.cacheReadTokens || 0))
          : null,
        budgetText ? h("span", { style: { color: colors.tertiary } }, budgetText) : null,
        context && context.pressure ? h("span", { style: { color: colors.error } }, "context pressure") : null
      );
    }

    function ModeChip(props) {
      var sessionId = props.sessionId;
      var runtime = props.useApp(function (snapshot) { return snapshot.sessions && snapshot.sessions[sessionId] ? snapshot.sessions[sessionId] : null; });
      useEffect(function () { props.refresh(); }, [sessionId, props.refresh]);
      var current = runtime && runtime.mode ? runtime.mode : "direct";
      return h("div", { style: { display: "inline-flex", alignItems: "center", gap: "4px" } },
        h("span", { style: { fontSize: "11px", color: colors.tertiary, marginRight: "2px" } }, "RLM"),
        MODES.map(function (mode) {
          var active = mode === current;
          return h("button", {
            key: mode,
            type: "button",
            title: "Switch AgentProlog session mode to " + mode,
            style: {
              height: "24px", borderRadius: "12px", border: "1px solid " + (active ? colors.accent : colors.border),
              background: active ? colors.accent : "transparent",
              color: active ? "#fff" : colors.secondary,
              fontSize: "11px", padding: "0 8px", cursor: "pointer",
            },
            onClick: function () {
              Promise.resolve(props.setMode(mode)).then(function () { props.refresh(); }).catch(function () {});
            },
          }, mode === "symbolic-recursive" ? "recursive" : mode);
        })
      );
    }

    var inject = ["slots", "sessions", "connection", "settingsScope", "remote"];

    function apply(ctx) {
      var controller = createController(ctx);
      ctx.effect(function () { return function () { controller.dispose(); }; }, "agentprolog ui controller");
      var sectionInjected = {
        hooks: { app: controller.store },
        refresh: controller.refresh,
        saveBudgets: controller.saveBudgets,
        resetBudget: controller.resetBudget,
        loadDir: controller.loadDir,
        loadGit: controller.loadGit,
        loadUrl: controller.loadUrl,
        resetSkills: controller.resetSkills,
        setAction: function (action) {
          controller.store.set(function (prev) { return Object.assign({}, prev, { action: action }); });
        },
      };
      ctx.slots.inject("settings.section", function () {
        return ctx.slots.register({
          name: "settings.section",
          id: "agentprolog",
          order: 20,
          label: function () { return "AgentProlog"; },
          inject: function () { return sectionInjected; },
        }, AgentPrologSection);
      });
      ctx.slots.inject("conversation.composer.dock", function () {
        return ctx.slots.register({
          name: "conversation.composer.dock",
          id: "agentprolog-context",
          order: 10,
          inject: function () {
            return {
              hooks: { app: controller.store },
              refresh: controller.refresh,
            };
          },
        }, ContextDock);
      });
      ctx.slots.inject("conversation.session.header.actions", function () {
        return ctx.slots.register({
          name: "conversation.session.header.actions",
          id: "agentprolog-mode",
          order: 5,
          inject: function (sessionId) {
            return {
              hooks: { app: controller.store },
              refresh: controller.refresh,
              setMode: function (mode) {
                var sessions = ctx.sessions;
                var binding = sessions && typeof sessions.binding === "function" ? sessions.binding(sessionId) : undefined;
                var session = binding && binding.session ? binding.session : undefined;
                if (!session || typeof session.command !== "function") return Promise.resolve();
                return session.command("/" + mode);
              },
            };
          },
        }, ModeChip);
      });
    }

    exports.apply = apply;
    exports.inject = inject;
    return module.exports;
  },
});
