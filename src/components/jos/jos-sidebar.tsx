import { Link, useRouterState } from "@tanstack/react-router";
import { ChevronRight } from "lucide-react";
import {
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarMenuSub,
  SidebarMenuSubButton,
  SidebarMenuSubItem,
  useSidebar,
} from "@/components/ui/sidebar";
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from "@/components/ui/collapsible";
import { JOS_GROUPS, JOS_TOP } from "@/lib/jos-nav";
import { useJosAccess } from "@/lib/jos";

// The sidebar while Jos Factory is the active factory: Overview, the four
// departments (collapsible, only those the user was granted), Settings and
// Audit Logs (Chairman/Admin).
export function JosSidebarContent() {
  const { state, setOpenMobile } = useSidebar();
  const collapsed = state === "collapsed";
  const pathname = useRouterState({ select: (s) => s.location.pathname });
  const access = useJosAccess();
  const close = () => setOpenMobile(false);

  const top = (item: (typeof JOS_TOP)[keyof typeof JOS_TOP]) => {
    const active = pathname === item.url;
    return (
      <SidebarMenuItem key={item.url}>
        <SidebarMenuButton asChild isActive={active} tooltip={item.title}>
          <Link to={item.url} onClick={close} className="flex items-center gap-2">
            <item.icon className="h-4 w-4" />
            {!collapsed && <span>{item.title}</span>}
          </Link>
        </SidebarMenuButton>
      </SidebarMenuItem>
    );
  };

  return (
    <SidebarGroup>
      {!collapsed && <SidebarGroupLabel>Jos Factory</SidebarGroupLabel>}
      <SidebarGroupContent>
        <SidebarMenu>
          {top(JOS_TOP.overview)}
          {JOS_GROUPS.filter((g) => access.can(g.dept)).map((g) => {
            const base = `/jos/${g.dept}`;
            const inGroup = pathname.startsWith(base + "/");
            return (
              <Collapsible key={g.dept} defaultOpen={inGroup} className="group/collapsible" asChild>
                <SidebarMenuItem>
                  <CollapsibleTrigger asChild>
                    <SidebarMenuButton isActive={inGroup && collapsed} tooltip={g.title}>
                      <g.icon className="h-4 w-4" />
                      {!collapsed && <span className="flex-1">{g.title}</span>}
                      {!collapsed && (
                        <ChevronRight className="h-4 w-4 transition-transform group-data-[state=open]/collapsible:rotate-90" />
                      )}
                    </SidebarMenuButton>
                  </CollapsibleTrigger>
                  <CollapsibleContent>
                    <SidebarMenuSub>
                      {g.pages.map((p) => {
                        const url = `${base}/${p.slug}`;
                        return (
                          <SidebarMenuSubItem key={p.slug}>
                            <SidebarMenuSubButton asChild isActive={pathname === url}>
                              <Link
                                to="/jos/$dept/$page"
                                params={{ dept: g.dept, page: p.slug }}
                                onClick={close}
                              >
                                <span>{p.title}</span>
                              </Link>
                            </SidebarMenuSubButton>
                          </SidebarMenuSubItem>
                        );
                      })}
                    </SidebarMenuSub>
                  </CollapsibleContent>
                </SidebarMenuItem>
              </Collapsible>
            );
          })}
          {access.isAdmin && top(JOS_TOP.settings)}
          {access.isAdmin && top(JOS_TOP.audit)}
        </SidebarMenu>
      </SidebarGroupContent>
    </SidebarGroup>
  );
}
