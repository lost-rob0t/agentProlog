:- module(agentprolog_example_hackmode_workspace,[agentprolog_config/1]).

/** Hackmode pentest workspace: full coding tools (bundled workspace
    tools + node syntax check) plus, when the operator sets
    AGENTPROLOG_HACKMODE=1, every hm-mcp tool imported per-run.
    Effect classification and the grant list live in
    agentprolog_hackmode_tools. TODO(upstream): move MCP import to
    prolog-rlm's tool-pack layer. */

:- use_module('../../prolog/agentprolog_hackmode_tools',
              [hackmode_tools/2, hackmode_capabilities/1]).

agentprolog_config(_{profile:main, mode:direct, tools:Tools,
                     capabilities:Capabilities}) :-
    getenv('AGENTPROLOG_EXAMPLE_PROJECT', Root),
    hackmode_tools(Root, Tools),
    hackmode_capabilities(Capabilities).
