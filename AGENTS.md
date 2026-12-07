# ShibaWalk release checks

Before a public App Store release, delegate an independent review to the project agent `release_security` in `.codex/agents/release-security.toml`. Give the reviewer the proposed release commit. Delegate an independent query and request review to `release_performance` in `.codex/agents/release-performance.toml` for the same commit. Confirm the GitHub check **Database isolation**, including the database query budget step, succeeded for that commit.

Review any issues the agent or tests find before publishing. Exercise the signed build on separate Apple accounts and a test Supabase project when the release changes authentication, sharing, or the database. Use synthetic routes for these checks.
