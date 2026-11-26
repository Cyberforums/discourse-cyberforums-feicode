export default {
  resource: "admin.adminPlugins.show",
  path: "/plugins",
  map() {
    this.route("cyberforums-feicode-status", { path: "status" });
  },
};
