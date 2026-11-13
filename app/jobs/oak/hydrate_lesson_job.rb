# frozen_string_literal: true

module Oak
  # Refreshes a stale Oak lesson outside the request, so the learner sees the
  # cached copy straight away instead of waiting on four Oak API calls.
  class HydrateLessonJob < ApplicationJob
    queue_as :default

    # Repeated page views enqueue the same lesson; only refresh it once.
    limits_concurrency to: 1, key: ->(lesson_id) { "oak_hydrate_lesson_#{lesson_id}" },
      duration: 5.minutes, on_conflict: :discard

    discard_on ActiveRecord::RecordNotFound

    def perform(lesson_id)
      lesson = Lesson.find(lesson_id)
      return unless LessonHydrator.stale?(lesson)

      LessonHydrator.call(lesson)
    end
  end
end
