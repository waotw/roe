# The Link check part of an import's report, asked for again by
# import_link_check_controller.js while the check the import requested is
# still running: 204 until it has run, then the finished part.
class Admin::ImportLinkChecksController < Admin::BaseController
  helper ImportReportHelper

  def show
    import = Import.find(params[:id])
    problems = helpers.import_link_problems(import)
    return head :no_content if problems.nil?

    render partial: "admin/shared/import_link_check", locals: { import: import, problems: problems }
  end
end
