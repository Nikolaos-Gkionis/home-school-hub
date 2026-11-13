# frozen_string_literal: true

require "test_helper"

module Oak
  class HydrateLessonJobTest < ActiveJob::TestCase
    setup do
      @lesson = Lesson.create!(
        year_group_key: "year_7",
        subject: "Science",
        unit: "Forces",
        title: "Gravity",
        external_url: "https://www.thenational.academy/pupils/lessons/job-lesson",
        oak_lesson_slug: "job-lesson",
        content_mode: Lesson::CONTENT_MODE_OAK_HUB,
        summary_json: { "lessonTitle" => "Old" }
      )
    end

    test "refreshes a stale lesson" do
      @lesson.update_columns(oak_synced_at: 8.days.ago)
      called_with = nil
      with_hydrator(->(lesson) { called_with = lesson }) do
        HydrateLessonJob.perform_now(@lesson.id)
      end
      assert_equal @lesson.id, called_with&.id
    end

    test "skips a lesson that was refreshed since it was enqueued" do
      @lesson.update_columns(oak_synced_at: 1.hour.ago)
      with_hydrator(->(_) { flunk "should not hydrate a fresh lesson" }) do
        HydrateLessonJob.perform_now(@lesson.id)
      end
    end

    test "discards when the lesson no longer exists" do
      id = @lesson.id
      @lesson.destroy!
      assert_nothing_raised { HydrateLessonJob.perform_now(id) }
    end

    private

    # Minitest 6 has no #stub; swap LessonHydrator.call for the block's duration.
    def with_hydrator(fake)
      original = LessonHydrator.method(:call)
      LessonHydrator.define_singleton_method(:call) { |lesson, **| fake.call(lesson) }
      yield
    ensure
      LessonHydrator.define_singleton_method(:call, original)
    end
  end
end
