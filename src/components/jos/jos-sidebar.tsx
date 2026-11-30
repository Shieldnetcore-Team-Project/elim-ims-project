import { Link, useRouterState } from "@tanstack/react-router";
import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  useSidebar,
} from "@/components/ui/sidebar";
import { JOS_GROUPS, JOS_TOP } from "@/lib/jos-nav";
import { useJosAccess } from "@/lib/jos";
import { usePageAccess } from "@/lib/page-access";

// The sidebar while Jos Factory is the active factory: Overview, one entry
// per department (only those the user was granted), Settings and Audit Logs
// (Chairman/Admin). A department's pages are tabs on its pages (user,
// 2026-11-30: no collapsible menus), see JosDeptTabs.
export function JosSidebarContent() {
  const { state, setOpenMobile } = useSidebar();
  const collapsed = state === "collapsed";
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  const access = useJosAccess();
  const close = () => setOpenMobile(false);

  const entry = (
    key: string,
    url: string,
    title: string,
    Icon: typeof JOS_TOP.overview.icon,
    active: boolean,
  ) => (
    <SidebarMenuItem key={key}>
      <SidebarMenuButton asChild isActive={active} tooltip={title}>
        <Link
          to={url}
          onClick={close}
          className={
            active
              ? "flex items-center gap-2 bg-sidebar-accent text-sidebar-accent-foreground"
              : "flex items-center gap-2 hover:bg-sidebar-accent/40 hover:text-sidebar-foreground"
          }
        >
          <Icon className="h-4 w-4" />
          {!collapsed && <span>{title}</span>}
        </Link>
      </SidebarMenuButton>
    </SidebarMenuItem>
  );

  const { overview, settings, audit, admin } = JOS_TOP;
  // Shown to whoever holds any Admin Panel tab, as in the Kubwa sidebar.
  const { canEntry } = usePageAccess();
  return (
    <SidebarGroup>
      {!collapsed && <SidebarGroupLabel>Jos Factory</SidebarGroupLabel>}
      <SidebarGroupContent>
        <SidebarMenu>
          {entry(
            "overview",
            overview.url,
            overview.title,
            overview.icon,
            pathname === overview.url,
          )}
          {JOS_GROUPS.filter((g) => access.can(g.dept)).map((g) =>
            entry(
              g.dept,
              `/jos/${g.dept}/${g.pages[0].slug}`,
              g.title,
              g.icon,
              pathname.startsWith(`/jos/${g.dept}/`),
            ),
          )}
          {canEntry("Admin Panel") &&
            entry("admin", admin.url, admin.title, admin.icon, pathname === admin.url)}
          {access.isAdmin &&
            entry(
              "settings",
              settings.url,
              settings.title,
              settings.icon,
              pathname === settings.url,
            )}
          {access.isAdmin &&
            entry("audit", audit.url, audit.title, audit.icon, pathname === audit.url)}
        </SidebarMenu>
      </SidebarGroupContent>
    </SidebarGroup>
  );
}
