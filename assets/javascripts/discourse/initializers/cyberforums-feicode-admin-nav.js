import { withPluginApi } from "discourse/lib/plugin-api";

const PLUGIN_ID = "discourse-cyberforums-feicode";

export default {
  name: "cyberforums-feicode-admin-nav",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");
    if (!currentUser?.admin) {
      return;
    }

    withPluginApi((api) => {
      api.setAdminPluginIcon(PLUGIN_ID, "code");
      api.addAdminPluginConfigurationNav(PLUGIN_ID, [
        {
          label: "cyberforums_feicode.admin.heading",
          route: "adminPlugins.show.cyberforums-feicode-status",
        },
      ]);
    });
  },
};
