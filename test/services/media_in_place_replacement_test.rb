require "test_helper"

class MediaInPlaceReplacementTest < ActiveSupport::TestCase
  setup do
    @images_dir = File.join(RoeSitePaths::SITE_MEDIA_PATH, "images")
    @variants_dir = File.join(@images_dir, "variants")
    FileUtils.mkdir_p(@variants_dir)

    @source = File.join(@images_dir, "replace-test.png")
    @web_path = "/media/images/replace-test.png"
    File.binwrite(@source, "old image bytes")
    old_time = Time.now - 120
    File.utime(old_time, old_time, @source)

    @small_variant = ImageVariantGenerator.variant_path_for(@source, :small)
    @small_webp = @small_variant.sub(File.extname(@small_variant), ".webp")
    File.binwrite(@small_variant, "old variant")
    File.binwrite(@small_webp, "old webp")
    variant_time = Time.now - 60
    File.utime(variant_time, variant_time, @small_variant)
    File.utime(variant_time, variant_time, @small_webp)

    @medium = Medium.create!(
      file_path: @web_path,
      media_type: "images",
      uploaded_at: old_time,
      variants_status: "complete"
    )
  end

  teardown do
    Medium.where(file_path: @web_path).delete_all
    FileUtils.rm_f(@source)
    ImageVariantGenerator.delete_variants(@source)
  end

  test "variant_exists? returns false when source file is newer than variant" do
    assert ImageVariantGenerator.variant_exists?(@source, :small)
    assert ImageVariantGenerator.webp_variant_exists?(@source, :small)

    # Overwrite source with a newer file
    File.binwrite(@source, "brand new image bytes!!")
    future = Time.now + 5
    File.utime(future, future, @source)

    refute ImageVariantGenerator.variant_exists?(@source, :small)
    refute ImageVariantGenerator.webp_variant_exists?(@source, :small)
  end

  test "ContentWatcher.process_file clears stale variants and refreshes metadata on in-place replacement" do
    File.binwrite(@source, "brand new image bytes!!")
    new_time = Time.now
    File.utime(new_time, new_time, @source)

    queued = []
    ImageVariantGenerator.stubs(:available?).returns(true)
    ImageVariantGenerator.stubs(:queue_baseline!).with { |path, force:| queued << [ path, force ]; true }

    ContentWatcher.send(:process_file, @source)

    refute File.exist?(@small_variant), "stale native variant should be deleted"
    refute File.exist?(@small_webp), "stale webp variant should be deleted"
    assert_equal [ [ @web_path, true ] ], queued

    @medium.reload
    assert_nil @medium.variants_status
    assert_in_delta new_time.to_i, @medium.uploaded_at.to_i, 2
  end

  test "LiveReloadController dir_stamp changes even when replaced with an older-mtime file" do
    controller = Admin::LiveReloadController.new
    stamp_before = controller.send(:dir_stamp, @images_dir)

    # Replace with a file that has a different size AND an older mtime
    File.binwrite(@source, "completely different content with longer size")
    older = Time.now - 86_400
    File.utime(older, older, @source)

    stamp_after = controller.send(:dir_stamp, @images_dir)
    refute_equal stamp_before, stamp_after
  end
end
