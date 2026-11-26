import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

export default class AdminPluginsShowCyberforumsFeicodeStatusRoute extends DiscourseRoute {
  model() {
    return ajax("/cyberforums-feicode/admin/status.json");
  }
}
