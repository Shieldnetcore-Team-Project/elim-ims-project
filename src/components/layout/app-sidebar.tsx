import { Link, useRouterState } from "@tanstack/react-router";
import {
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarHeader,
  SidebarFooter,
  useSidebar,
} from "@/components/ui/sidebar";
import { activeNavTitle, itemUrls, nav } from "@/lib/nav";
import { entryUrl, usePageAccess } from "@/lib/page-access";
import { usePendingAttention } from "@/lib/pending-attention";
import { Badge } from "@/components/ui/badge";
import { useIsJos } from "@/lib/jos";
import { useActiveFactoryCode } from "@/lib/factory-store";
import { JosSidebarContent } from "@/components/jos/jos-sidebar";

export function AppSidebar() {
  const { state, setOpenMobile } = useSidebar();
  const collapsed = state === "collapsed";
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  const fromSection = useRouterState({ select: (s) => s.location.state?.section });
  const activeTitle = activeNavTitle(pathname, fromSection);
  // Each page is allowed on its own (Admin Panel → Users → Page access);
  // an entry shows when any of its pages is allowed.
  const { canPage, canEntry } = usePageAccess();
  const { byUrl } = usePendingAttention();
  const isJos = useIsJos();
  // Delivery Vouchers are Kubwa only (user, 2026-12-24); Kubwa's code is "water".
  const isKubwa = useActiveFactoryCode() === "water";

  return (
    // Opens and collapses only through the toggle button (or its keyboard
    // shortcut); hovering doesn't change it.
    <Sidebar collapsible="icon">
      <SidebarHeader className="border-b border-sidebar-border">
        <div className="flex items-center justify-center px-2 py-2">
          {collapsed ? (
            <div className="h-8 w-8 shrink-0 overflow-hidden rounded-xl">
              <img
                src="/assets/elim-logo.png"
                alt="Elim Table Water"
                className="h-full w-full object-cover object-center"
              />
            </div>
          ) : (
            // Sized to the logo itself (about 2:1), so no background shows
            // around it; centred, with rounded corners.
            <img
              src="/assets/elim-logo.png"
              alt="Elim Table Water"
              className="h-12 w-auto rounded-2xl"
            />
          )}
        </div>
      </SidebarHeader>
      <SidebarContent>
        {/* Jos Factory has its own departments and pages (2026-11-29). */}
        {isJos && <JosSidebarContent />}
        {!isJos &&
          nav.map((group) => {
            const items = group.items.filter(
              (item) => canEntry(item.title) && (isKubwa || item.url !== "/delivery-vouchers"),
            );
            if (items.length === 0) return null;
            return (
              <SidebarGroup key={group.section}>
                {!collapsed && <SidebarGroupLabel>{group.section}</SidebarGroupLabel>}
                <SidebarGroupContent>
                  <SidebarMenu>
                    {items.map((item) => {
                      // An entry covers its own url plus any tab routes grouped
                      // under it (e.g. Retail -> /sales-returns) for the
                      // pending-count badge. Only one entry is highlighted: a
                      // page under two entries follows the one it was opened from.
                      const pending = itemUrls(item).reduce((n, u) => n + (byUrl.get(u) ?? 0), 0);
                      const active = item.title === activeTitle;
                      return (
                        <SidebarMenuItem key={item.title}>
                          <SidebarMenuButton asChild isActive={active}>
                            <Link
                              to={entryUrl(item, canPage)}
                              state={{ section: item.title }}
                              // On mobile the sidebar is a sheet; close it so the page shows.
                              onClick={() => setOpenMobile(false)}
                              className={
                                active
                                  ? "flex items-center gap-2 bg-sidebar-accent text-sidebar-accent-foreground"
                                  : "flex items-center gap-2 hover:bg-sidebar-accent/40 hover:text-sidebar-foreground"
                              }
                            >
                              <span className="relative">
                                <item.icon className="h-4 w-4" />
                                {collapsed && pending > 0 && (
                                  <span className="absolute -right-1 -top-1 h-2 w-2 rounded-full bg-destructive" />
                                )}
                              </span>
                              {!collapsed && (
                                <span className="flex flex-1 items-center justify-between gap-2">
                                  <span>{item.title}</span>
                                  {pending > 0 && (
                                    <Badge
                                      variant="destructive"
                                      className="h-5 min-w-5 justify-center rounded-full px-1 text-[10px]"
                                    >
                                      {pending > 99 ? "99+" : pending}
                                    </Badge>
                                  )}
                                </span>
                              )}
                            </Link>
                          </SidebarMenuButton>
                        </SidebarMenuItem>
                      );
                    })}
                  </SidebarMenu>
                </SidebarGroupContent>
              </SidebarGroup>
            );
          })}
      </SidebarContent>
      <SidebarFooter>
        {!collapsed && (
          <div className="px-2 py-2 text-[10px] text-sidebar-foreground/50">v1.0 · Phase 1</div>
        )}
      </SidebarFooter>
    </Sidebar>
  );
}
