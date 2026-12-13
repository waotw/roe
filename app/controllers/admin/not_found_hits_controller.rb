# Admin → 404s: addresses visitors asked for that didn't exist (NotFoundHit),
# busiest first, each one a redirect away. ADD REDIRECT writes the rule to
# redirects.yml through RedirectManager, the same writer renames use, so
# chains collapse; Site Sync merges the file with the other side's
# (SiteSync::RedirectMerge). Most useful on live, where visitors are.
class Admin::NotFoundHitsController < Admin::BaseController
  def index
    @show_noise = params[:noise] == "1"
    @hits = NotFoundHit.waiting(include_noise: @show_noise)
    @noise_count = NotFoundHit.noise_count
    @ignored = NotFoundHit.where.not(ignored_at: nil).count
    @redirected = NotFoundHit.redirected_count
  end

  # POST /admin/404s/redirect — path, to.
  def redirect
    hit = NotFoundHit.find_by!(path: params[:path].to_s)
    to = params[:to].to_s.strip
    return redirect_to(admin_not_found_hits_path, alert: "Choose a new URL where #{hit.path} should be sent.") if to.empty?

    result = RedirectManager.add_301(from: hit.path, to: to)
    if result.from == result.to
      redirect_to admin_not_found_hits_path, alert: "#{hit.path} can't redirect to itself."
    else
      # Kept: the list counts it as redirected (NotFoundHit.waiting).
      redirect_to admin_not_found_hits_path, notice: "#{result.from} now goes to #{result.to}."
    end
  end

  # POST /admin/404s/ignore — path. Leaves it a 404 and off the list.
  def ignore
    NotFoundHit.where(path: params[:path].to_s).update_all(ignored_at: Time.current)
    redirect_to admin_not_found_hits_path
  end

  # DELETE /admin/404s — empties the list, ignored addresses included.
  def clear
    NotFoundHit.delete_all
    redirect_to admin_not_found_hits_path
  end
end
