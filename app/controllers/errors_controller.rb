# Addresses no route answers (config/routes.rb's last route) get the same
# 404 page as a post or page that isn't there (render_not_found).
class ErrorsController < SiteController
  def not_found
    raise ActiveRecord::RecordNotFound
  end
end
