/**
 * The plan a user actually gets, and whether one of their agents may still
 * report under it.
 *
 * Every feature gate goes through planForUser() so that a member of a team
 * gets the plan its owner pays for: Operator's "team and family accounts".
 * A gate that read only the member's own profile would charge the owner for
 * seats that unlock nothing.
 */
import type { Env } from "./index";
import { dbSelect } from "./supabase";
import { getEffectivePlan, getLimits, withTeamPlans, type PlanName, type ProfileForPlan } from "./plans";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const PROFILE_PLAN_COLUMNS = "plan,trial_ends_at,subscription_status,current_period_end";

/** Plans of the owners of every team this user is an active member of. */
async function teamOwnerPlans(env: Env, userId: string): Promise<PlanName[]> {
  const memberships = await dbSelect<{ team_id: string }>(env, "team_members", {
    select: "team_id",
    filters: { user_id: `eq.${userId}`, status: "eq.active" },
    limit: 50,
  });
  const teamIds = memberships.map((m) => m.team_id).filter((id) => UUID_RE.test(id));
  if (!teamIds.length) return [];

  const teams = await dbSelect<{ owner_id: string }>(env, "teams", {
    select: "owner_id",
    filters: { id: `in.(${teamIds.join(",")})` },
    limit: 50,
  });
  const ownerIds = [...new Set(teams.map((t) => t.owner_id))].filter((id) => UUID_RE.test(id) && id !== userId);
  if (!ownerIds.length) return [];

  const owners = await dbSelect<ProfileForPlan>(env, "profiles", {
    select: PROFILE_PLAN_COLUMNS,
    filters: { user_id: `in.(${ownerIds.join(",")})` },
    limit: 50,
  });
  return owners.map((o) => getEffectivePlan(o));
}

/**
 * The user's effective plan, counting team membership. Pass the profile when
 * the caller has already loaded it, to save a query.
 */
export async function planForUser(
  env: Env,
  userId: string,
  profile?: ProfileForPlan | null,
): Promise<PlanName> {
  const own = profile !== undefined
    ? profile
    : (await dbSelect<ProfileForPlan>(env, "profiles", {
        select: PROFILE_PLAN_COLUMNS,
        filters: { user_id: `eq.${userId}` },
        limit: 1,
      }))[0] ?? null;
  const base = getEffectivePlan(own);
  if (base === "operator") return base;
  return withTeamPlans(base, await teamOwnerPlans(env, userId));
}

interface AgentRow {
  id: string;
  created_at: string;
}

/**
 * The user's agents that the plan covers: the oldest ones, up to the plan's
 * agent limit. When a trial ends or a subscription lapses, the agents
 * registered first keep reporting and the rest pause until the user upgrades
 * or removes some. Registration alone cannot enforce the limit, because the
 * agents were registered while the bigger plan was active.
 */
export async function agentsWithinPlan(env: Env, userId: string, plan: PlanName): Promise<{ allowed: Set<string>; all: Set<string> }> {
  const rows = await dbSelect<AgentRow>(env, "agents", {
    select: "id,created_at",
    filters: { user_id: `eq.${userId}` },
    limit: 1000,
  });
  rows.sort((a, b) => (a.created_at < b.created_at ? -1 : a.created_at > b.created_at ? 1 : a.id < b.id ? -1 : 1));
  const max = getLimits(plan).maxAgents;
  return {
    allowed: new Set(rows.slice(0, max).map((r) => r.id)),
    all: new Set(rows.map((r) => r.id)),
  };
}

export type AgentCheck = "ok" | "unknown_agent" | "over_plan_limit";

/**
 * Whether data sent with this agent_id may be stored. No agent_id means a
 * scan or incident sent by hand (the desktop app's on-demand scan), which
 * every plan includes.
 */
export async function checkAgent(env: Env, userId: string, agentId: unknown, plan: PlanName): Promise<AgentCheck> {
  if (agentId === undefined || agentId === null || agentId === "") return "ok";
  if (typeof agentId !== "string" || !UUID_RE.test(agentId)) return "unknown_agent";
  const { allowed, all } = await agentsWithinPlan(env, userId, plan);
  if (allowed.has(agentId)) return "ok";
  return all.has(agentId) ? "over_plan_limit" : "unknown_agent";
}
