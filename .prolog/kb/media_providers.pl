:- module(agentprolog_media_providers,
          [media_provider_adapter/3,
           media_discovery_endpoint/3,
           media_generation_endpoint/3,
           media_tool_effect/2,
           media_bridge_contract/2]).

/* Verified 2026-12-27 against the live NanoGPT public catalog and
   packages/agentprolog/test/media.test.ts. */

% Adapter id, route type and supported media kinds.
media_provider_adapter(nanogpt, nanogpt, [image, video, audio]).

% Auto-discovery is public (no key needed); generation needs apiKeyEnv.
media_discovery_endpoint(nanogpt, image, '/api/v1/images/models').
media_discovery_endpoint(nanogpt, image_fallback, '/api/v1/image-models').
media_discovery_endpoint(nanogpt, video, '/api/v1/video-models').
media_discovery_endpoint(nanogpt, audio, '/api/v1/audio-models?type=all').

media_generation_endpoint(nanogpt, image, 'POST /api/v1/images').
media_generation_endpoint(nanogpt, video, 'POST /api/generate-video').
media_generation_endpoint(nanogpt, video_status, 'GET /api/video/status?requestId=...').
media_generation_endpoint(nanogpt, audio, 'POST /api/v1/audio/speech').

% Tool names and sidecar effect classes (read vs effectful network_write).
media_tool_effect(media_list_models, read).
media_tool_effect(generate_image, network_write).
media_tool_effect(generate_video, network_write).
media_tool_effect(generate_audio, network_write).

% Host plugin registers DSH tools and configures the sidecar proxy registry;
% sidecar opens an rlm_effect store and grants allow_session authority.
media_bridge_contract(dsh_registration, 'ctx.get("tools").register per media tool').
media_bridge_contract(sidecar_configuration, 'tools.configure sends loopback url+token and sidecar tool schemas').
media_bridge_contract(sidecar_authority, 'session.start sets rlm_set_authority(session(Id), allow_session)').
media_bridge_contract(output_confinement, 'generated files stay under workspace outputDir (default generated/media)').
media_bridge_contract(direct_strategy, 'direct mode uses strategy(native) when host tools are registered').
media_bridge_contract(json_schema_normalization, 'sidecar converts JSON-decoded type/required/items strings to atoms before rlm_tool registration').
media_bridge_contract(budget_merge, 'payload budget updates (time_limit + call/token caps) merge into the mode budget without duplicate keys; special budget_value clauses are cut-disjoint').
