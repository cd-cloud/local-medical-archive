import { useEffect, useState } from "react";

/** 极简 hash 路由:#/home、#/encounters、#/encounters/<id> … */

export type Route = { name: string; param: string | null };

export function parseHash(): Route {
  const h = window.location.hash.replace(/^#\/?/, "");
  const [name, param] = h.split("/");
  return { name: name || "home", param: param || null };
}

export function navigate(name: string, param?: string) {
  window.location.hash = param ? `#/${name}/${param}` : `#/${name}`;
}

export function useRoute(): Route {
  const [route, setRoute] = useState<Route>(parseHash);
  useEffect(() => {
    const onChange = () => setRoute(parseHash());
    window.addEventListener("hashchange", onChange);
    return () => window.removeEventListener("hashchange", onChange);
  }, []);
  return route;
}
