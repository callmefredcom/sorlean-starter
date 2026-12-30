"""The company's own actions, served by the gateway (the rules themselves live in SQL, in migrations/).

    GET  /custom/actions            the actions the caller may run, with their arguments
    POST /custom/actions/<name>     run custom.<name>, with the arguments as the JSON body (without their p_ prefix)

An action is a function of the schema "custom" whose comment starts with "@action", as in SORlean itself: adding one
in a migration is enough, no Python changes. Each call is an API request like any other: gateway.api_call
authenticates the caller's key or session token, counts its rate limits, takes on the caller's database role and runs
the function in the request's transaction, so permissions, refusals (core.fail) and dry runs behave as everywhere.
"""
import json

SCHEMA = "custom"

ACTIONS = """
select p.proname, p.proretset, p.prorettype::regtype::text,
       coalesce(p.proargnames[1:p.pronargs], '{}'::text[]),   -- the input arguments come first; the columns of "returns table" follow
       array(select format_type(a.t, null) from unnest(p.proargtypes::oid[]) with ordinality as a(t, i) order by a.i),
       p.pronargdefaults, obj_description(p.oid, 'pg_proc')
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = %s and p.prokind = 'f' and (p.proargmodes is null or p.proargmodes <@ array['i', 't']::"char"[])
   and obj_description(p.oid, 'pg_proc') like '@action%%' and has_function_privilege(p.oid, 'execute')
   and (%s::text is null or p.proname = %s)
 order by p.proname
"""


def setup(gateway, api):
    return Custom(gateway, api)


def key_of(arg):
    return arg[2:] if arg.startswith("p_") else arg


class Custom:
    def __init__(self, gateway, api):
        self.gateway, self.api = gateway, api

    def route(self, req, parts):
        if parts[:2] != [SCHEMA, "actions"]:
            return None
        if req.method == "GET" and len(parts) == 2:
            return self.gateway.api_call(req, parts, self.listing)
        if req.method == "POST" and len(parts) == 3:
            return self.gateway.api_call(req, parts, lambda cur, ident: self.call(cur, req, parts[2]))
        return None

    def actions(self, cur, name=None):
        """The schema's actions the caller may run, as catalog rows. A name declared twice, or with unnamed arguments, is
        not served: the JSON body names every argument."""
        rows = cur.execute(ACTIONS, (SCHEMA, name, name)).fetchall()
        seen = [r[0] for r in rows]
        return [r for r in rows if seen.count(r[0]) == 1 and len(r[3]) == len(r[4]) and all(r[3])]

    def listing(self, cur, ident):
        return 200, {"data": [{"name": name, "summary": (comment or "")[len("@action"):].strip(), "returns": ("setof " if is_set else "") + result,
                               "arguments": [{"name": key_of(a), "type": t, "required": i < len(names) - defaults}
                                             for i, (a, t) in enumerate(zip(names, types))]}
                              for name, is_set, result, names, types, defaults, comment in self.actions(cur)]}

    def call(self, cur, req, name):
        api, S = self.api, self.api.S
        rows = self.actions(cur, name)
        if not rows:
            raise api.Problem(404, "no_such_action", f"no action {SCHEMA}.{name}", f"GET /{SCHEMA}/actions lists them.")
        _, is_set, result, names, types, defaults, _ = rows[0]
        params = {key_of(a): (a, t, i < len(names) - defaults) for i, (a, t) in enumerate(zip(names, types))}
        body = req.json()
        if not isinstance(body, dict):
            raise api.Problem(400, "bad_request", "request body must be a JSON object")
        unknown = [k for k in body if k not in params]
        if unknown:
            raise api.Problem(400, "unknown_field", f"{SCHEMA}.{name} has no argument {unknown[0]}", f"Arguments: {', '.join(params) or 'none'}.", unknown[0])
        missing = [k for k, (_, _, required) in params.items() if required and k not in body]
        if missing:
            raise api.Problem(400, "missing_argument", f"missing required argument(s): {', '.join(missing)}", field=missing[0])
        args = []
        for k, v in body.items():
            arg, typ, _ = params[k]
            if typ in ("jsonb", "json"):
                lit = S.SQL("{}::jsonb").format(S.Literal(json.dumps(v)))
            elif isinstance(v, list):
                lit = S.SQL("{}::" + typ).format(S.Literal([None if x is None else str(x) for x in v]))
            elif isinstance(v, dict):
                raise api.Problem(400, "bad_request", f"argument {k} must be a {typ}", field=k)
            else:
                lit = S.SQL("{}::" + typ).format(S.Literal(None if v is None else ("true" if v is True else "false" if v is False else str(v))))
            args.append(S.SQL("{} => ").format(S.Identifier(arg)) + lit)
        fn = S.SQL("{}({})").format(S.Identifier(SCHEMA, name), S.SQL(", ").join(args))
        if is_set:
            res = cur.execute(S.SQL("select coalesce(jsonb_agg(to_jsonb(r)), '[]')::text from {} r").format(fn)).fetchone()[0]
        elif result == "void":
            cur.execute(S.SQL("select {}").format(fn))
            res = "null"
        else:
            res = cur.execute(S.SQL("select coalesce(to_jsonb({}), 'null')::text").format(fn)).fetchone()[0]
        return 200, api.Raw('{"result": ' + res + "}")
