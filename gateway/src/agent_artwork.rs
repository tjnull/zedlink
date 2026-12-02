// Artwork inventory from gateway/web/icons/agents/sources.json.
macro_rules! artwork {
    ($($id:literal),* $(,)?) => {
        pub fn get(file: &str) -> Option<&'static [u8]> {
            match file {
                $(concat!($id, ".svg") => Some(include_bytes!(concat!("../web/icons/agents/", $id, ".svg"))),)*
                _ => None,
            }
        }
    };
}

artwork! {
    "agoragentic-acp",
    "amp-acp",
    "antigravity-acp",
    "auggie",
    "autohand",
    "bob",
    "claude-acp",
    "cline",
    "codebuddy-code",
    "codex-acp",
    "cortex-code",
    "corust-agent",
    "crow-cli",
    "cursor",
    "deepagents",
    "devin",
    "dimcode",
    "dirac",
    "factory-droid",
    "fast-agent",
    "gemini",
    "github-copilot-cli",
    "glm-acp-agent",
    "goose",
    "grok-build",
    "harn",
    "hermes-agent",
    "junie",
    "kilo",
    "kimchi",
    "kimi",
    "kimi-code",
    "kiro",
    "minimax-code",
    "minion-code",
    "mistral-vibe",
    "muse-code",
    "nova",
    "opencode",
    "opencode-v2",
    "pi-acp",
    "poolside",
    "qoder",
    "qwen-code",
    "sigit",
    "stakpak",
    "vtcode",
    "zed-agent",
}
