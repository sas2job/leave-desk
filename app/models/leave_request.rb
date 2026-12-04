class LeaveRequest < ApplicationRecord
  include StatutoryLeaveRules
  include ConfiguredCalendarSubmission
  include InternalSickLeave
  include AnnualLeaveAccounting
  COMMENT_MAX_LENGTH = 2_000
  MINUTES_PER_DAY = 1_440
  HALF_DAY_MINUTES = 720
  WORKDAY_START_MINUTE = 9 * 60
  WORKDAY_END_MINUTE = 18 * 60
  START_TIME_OPTIONS = (WORKDAY_START_MINUTE...WORKDAY_END_MINUTE).step(15).map do |minute|
    value = format("%02d:%02d", *minute.divmod(60))
    [ value, value ]
  end.freeze
  END_TIME_OPTIONS = ((WORKDAY_START_MINUTE + 15)..WORKDAY_END_MINUTE).step(15).map do |minute|
    value = format("%02d:%02d", *minute.divmod(60))
    [ value, value ]
  end.freeze

  attr_accessor :start_time, :end_time

  class InvalidTransition < StandardError; end
  class ReviewNotAuthorized < StandardError; end

  enum :status, { pending: 0, approved: 1, rejected: 2, cancelled: 3, recalled: 4, interrupted: 5 }
  enum :start_part, { morning: 0, afternoon: 1 }, prefix: :starts,
    default: :morning, validate: true
  enum :end_part, { morning: 0, afternoon: 1 }, prefix: :ends,
    default: :afternoon, validate: true

  belongs_to :employee, class_name: "User", inverse_of: :leave_requests
  belongs_to :leave_type
  belongs_to :region, optional: true
  belongs_to :reviewer, class_name: "User", inverse_of: :reviewed_leave_requests,
    optional: true
  has_many :events, class_name: "LeaveRequestEvent", dependent: :restrict_with_exception
  has_many :leave_recalls, dependent: :restrict_with_exception

  validates :starts_on, :ends_on, presence: true
  validates :employee_comment, length: { maximum: COMMENT_MAX_LENGTH }, if: :will_save_change_to_employee_comment?
  validates :review_comment, length: { maximum: COMMENT_MAX_LENGTH }, if: :will_save_change_to_review_comment?
  validate :dates_are_supported
  validate :dates_are_in_current_year, on: :create
  validate :starts_on_is_not_in_the_past, on: :create
  validate :ends_on_is_not_before_starts_on
  validate :reviewer_is_not_employee
  validate :leave_type_is_active, on: :create
  validate :period_does_not_overlap_active_request
  validate :period_boundaries_are_in_order
  validate :birthday_leave_is_one_full_day, on: :create
  validate :duration_is_positive
  validate :leave_type_id_has_valid_syntax
  validate :calculation_inputs_are_unchanged, on: :update
  before_validation :parse_precise_times, on: :create
  before_validation :set_region_from_employee, on: :create
  before_validation :store_duration, on: :create
  after_create :record_created_event
  after_create :record_calendar_unverified_event, if: :calendar_unverified?

  def save(**options)
    with_persistence_locks { super }
  end

  def save!(**options)
    with_persistence_locks { super }
  end

  def approve!(by:, comment: nil, legal_review: nil)
    raise InvalidTransition, "Семейный отпуск регистрирует администратор по документам" if family_leave?

    review!(new_status: :approved, by:, comment:, legal_review:)
  end

  def reject!(by:, comment: nil)
    raise InvalidTransition, "Семейный отпуск нельзя отклонить; запросите уточнение документов" if family_leave?

    review!(new_status: :rejected, by:, comment:)
  end

  def cancel!(by: employee)
    with_lock do
      raise InvalidTransition, "Отменить можно только заявку на рассмотрении или одобренную заявку" unless pending? || approved?
      raise InvalidTransition, "Закрытый больничный сохраняется в истории" if sick_closed_on.present?
      if family_leave? && approved? && starts_on <= employee_today
        raise InvalidTransition, "Начавшийся семейный отпуск сохраняется; для ухода оформите заявление о выходе"
      end

      previous_status = status
      lock_employee!
      used_birthday = leave_type.code == "BIRTHDAY" && approved? && starts_on <= employee_today
      withdraw_sick_extensions!(by:) if sick_leave?
      update!(status: :cancelled, birthday_used: birthday_used || used_birthday)
      record_event!(:cancelled, by:, from_status: previous_status)
    end
  end

  def employee_today
    Time.current.in_time_zone(employee.time_zone).to_date
  end

  def recallable?
    approved? && employee.active? && leave_type.code == "ANNUAL" && !calendar_unverified? &&
      starts_on <= employee_today && ends_on > employee_today &&
      (precise_time? ? start_minute.zero? && end_minute == MINUTES_PER_DAY : starts_morning? && ends_afternoon?)
  end

  def effective_ends_on
    (recalled_on || returned_on) ? (recalled_on || returned_on) - 1 : ends_on
  end

  def approved_or_recalled?
    approved? || recalled? || interrupted?
  end

  def duration_in_days
    return duration_minutes / MINUTES_PER_DAY.to_f if persisted? && duration_minutes

    if persisted? && duration_half_days
      return duration_half_days.even? ? duration_half_days / 2 : duration_half_days / 2.0
    end

    calendar_duration_in_days
  end

  def calendar_duration_in_days
    return if leave_type.blank? || !dates_supported? || ends_on < starts_on

    return calendar_duration_in_minutes / MINUTES_PER_DAY.to_f if precise_time?

    days = ends_on.jd - starts_on.jd + 1
    days -= PublicHoliday.count_between(starts_on, ends_on, region_id:) if statutory_excludes_holidays?
    days -= 0.5 if starts_afternoon? && counted_calendar_date?(starts_on)
    days -= 0.5 if ends_morning? && counted_calendar_date?(ends_on)
    days
  end

  def calendar_duration_in_minutes
    return unless leave_type && dates_supported? && ends_on >= starts_on && precise_time?

    days = ends_on.jd - starts_on.jd + 1
    days -= PublicHoliday.count_between(starts_on, ends_on, region_id:) if statutory_excludes_holidays?
    minutes = days * MINUTES_PER_DAY
    minutes -= start_minute if counted_calendar_date?(starts_on)
    minutes -= MINUTES_PER_DAY - end_minute if counted_calendar_date?(ends_on)
    minutes
  end

  def precise_time?
    !start_minute.nil? && !end_minute.nil?
  end

  def period_start_minute
    starts_on.jd * MINUTES_PER_DAY + (start_minute || (starts_afternoon? ? HALF_DAY_MINUTES : 0))
  end

  def period_end_minute
    return returned_on.jd * MINUTES_PER_DAY if returned_on
    return recalled_on.jd * MINUTES_PER_DAY if recalled_on

    ends_on.jd * MINUTES_PER_DAY + (end_minute || (ends_morning? ? HALF_DAY_MINUTES : MINUTES_PER_DAY))
  end

  def start_time_label
    precise_time? ? format("%02d:%02d", *start_minute.divmod(60)) : (starts_afternoon? ? "после полудня" : "с утра")
  end

  def end_time_label
    precise_time? ? format("%02d:%02d", *end_minute.divmod(60)) : (ends_morning? ? "до полудня" : "до конца дня")
  end

  def overlapping_active_request
    return if employee_id.blank? || !dates_supported?

    self.class.where(employee_id:, status: %i[pending approved recalled interrupted])
      .where.not(id:).where("starts_on <= ? AND ends_on >= ?", ends_on, starts_on)
      .includes(:leave_type).order(:starts_on, :id)
      .detect { |request| time_slots_overlap?(request) }
  end

  def self.overlap_error_message(other)
    return "Период пересекается с другой активной заявкой; обновите список заявок" unless other

    status_label = other.pending? ? "на рассмотрении" : "одобрена"
    "Период пересекается с заявкой №#{other.id} «#{other.leave_type.name}» " \
      "(#{status_label}): #{other.starts_on.strftime('%d.%m.%Y')} #{other.start_time_label} — " \
      "#{other.ends_on.strftime('%d.%m.%Y')} #{other.end_time_label}"
  end

  def calendar_years
    return [] unless dates_supported? && ends_on >= starts_on

    (starts_on.year..ends_on.year).to_a
  end

  def missing_regional_calendar_years
    return [] unless region_id

    calendar_years - RegionalCalendar.where(region_id:, year: calendar_years, complete: true).pluck(:year)
  end

  def reconcile_calendar!(by:)
    raise InvalidTransition, "Проверить календарь может только администратор" unless by&.administrator?

    FederalCalendar.with_year_locks(calendar_years) do
      FederalCalendar.uncached do
        calendars = FederalCalendar.where(year: calendar_years).order(:year).lock("FOR UPDATE").load
        missing_years = calendar_years - calendars.map(&:year)
        raise InvalidTransition, missing_calendars_message(missing_years) if missing_years.any?

        with_lock do
          raise InvalidTransition, "Календарь заявки уже проверен" unless calendar_unverified?

          # Submission locks the employee before the region. Keep the same
          # order here so a request for another year cannot deadlock with it.
          lock_employee!
          if region_id
            Region.where(id: region_id).lock("FOR UPDATE").first
            regional_calendars = RegionalCalendar.where(region_id:, year: calendar_years, complete: true)
              .order(:year).lock("FOR UPDATE").load
            missing_regional_years = calendar_years - regional_calendars.map(&:year)
            if missing_regional_years.any?
              raise InvalidTransition, "Региональный календарь #{missing_regional_years.join(', ')} года не подтверждён полностью"
            end
          end

          new_duration = calendar_duration_in_days
          raise InvalidTransition, "Новый расчёт не даёт положительной длительности" unless new_duration&.positive?

          if precise_time?
            previous_duration = duration_minutes
            update!(duration_minutes: calendar_duration_in_minutes, calendar_unverified: false)
            comment = "Продолжительность: #{previous_duration} → #{duration_minutes} мин."
          else
            previous_duration = duration_in_days
            update!(duration_half_days: (new_duration * 2).to_i, calendar_unverified: false)
            comment = "Продолжительность: #{previous_duration} → #{new_duration} дн."
          end
          record_event!(:calendar_reconciled, by:, from_status: status,
            comment:)
        end
      end
    end
  end

  def flag_calendar_for_review!
    with_lock do
      return if sick_leave?
      return unless pending? || approved?
      return if calendar_unverified?

      update!(calendar_unverified: true)
      record_event!(:calendar_unverified, by: nil, from_status: status,
        comment: "Праздничные даты изменились; расчёт требует проверки администратора")
    end
  end

  private

  def with_persistence_locks
    return yield unless leave_type_id.present? && (new_record? || will_save_change_to_leave_type_id?)

    self.class.transaction do
      locked_type = LeaveType.uncached do
        LeaveType.where(id: leave_type_id).lock("FOR UPDATE").first
      end
      association(:leave_type).target = locked_type
      result = if new_record?
        with_calendar_locks do
          yield
        end
      else
        yield
      end
      raise ActiveRecord::Rollback if result == false
      result
    end
  end

  def with_calendar_locks
    if calendar_years.empty?
      lock_employee!
      return yield
    end

    FederalCalendar.with_year_locks(calendar_years) do
      FederalCalendar.uncached do
        FederalCalendar.where(year: calendar_years).order(:year).lock("FOR UPDATE").load
        lock_employee!
        if employee&.region_id
          Region.where(id: employee.region_id).lock("FOR UPDATE").first
          RegionalCalendar.where(region_id: employee.region_id, year: calendar_years)
            .order(:year).lock("FOR UPDATE").load
        end
        yield
      end
    end
  end

  def lock_employee!
    locked_employee = User.uncached do
      User.where(id: employee_id).lock("FOR UPDATE").first
    end
    association(:employee).target = locked_employee
  end

  def set_region_from_employee
    self.region_id = employee&.region_id
  end

  def leave_type_id_has_valid_syntax
    raw_id = attribute_before_type_cast("leave_type_id")
    return if raw_id.is_a?(Integer) && raw_id.positive?
    return if raw_id.is_a?(String) && raw_id.match?(/\A[1-9]\d*\z/)

    errors.add(:leave_type, "должен быть выбран из списка")
  end

  def dates_are_supported
    errors.add(:starts_on, SupportedCalendarPeriod.date_error) if starts_on && !supported_date?(starts_on)
    errors.add(:ends_on, SupportedCalendarPeriod.date_error) if ends_on && !supported_date?(ends_on)
  end

  def dates_are_in_current_year
    return if statutory_leave? || sick_leave?
    return unless dates_supported?
    return if starts_on.year == Date.current.year && ends_on.year == Date.current.year

    errors.add(:base, "Оформить отсутствие можно только в текущем календарном году")
  end

  def starts_on_is_not_in_the_past
    return if family_leave? || sick_leave?
    return unless supported_date?(starts_on)
    return if starts_on >= Date.current

    errors.add(:starts_on, "не может быть раньше сегодняшнего дня")
  end

  def calculation_inputs_are_unchanged
    fields = %i[leave_type_id region_id starts_on ends_on start_part end_part start_minute end_minute]
    fields -= %i[ends_on start_minute end_minute] if @changing_sick_period && sick_leave? && approved?
    return unless fields.any? { |field| will_save_change_to_attribute?(field) }

    errors.add(:base, "Даты и способ расчёта сохранённой заявки нельзя изменить; отмените её и создайте новую")
  end

  def parse_precise_times
    return if start_time.nil? && end_time.nil?

    self.start_minute = parse_time_of_day(start_time, allow_end_of_day: false)
    self.end_minute = parse_time_of_day(end_time, allow_end_of_day: true)
    errors.add(:start_time, "укажите в формате ЧЧ:ММ") if start_minute.nil?
    errors.add(:end_time, "укажите в формате ЧЧ:ММ") if end_minute.nil?
  end

  def parse_time_of_day(value, allow_end_of_day:)
    return MINUTES_PER_DAY if allow_end_of_day && value == "24:00"
    return if allow_end_of_day && value == "00:00"
    return unless value.is_a?(String) && value.match?(/\A(?:[01]\d|2[0-3]):[0-5]\d\z/)

    hours, minutes = value.split(":").map!(&:to_i)
    hours * 60 + minutes
  end

  def store_duration
    FederalCalendar.uncached do
      if precise_time?
        self.duration_minutes = calendar_duration_in_minutes
        self.duration_half_days = nil
      else
        calculated_duration = duration_in_days
        self.duration_half_days = (calculated_duration * 2).to_i if calculated_duration
      end
      years = calendar_years
      self.calendar_unverified = false if family_leave? || sick_leave?
      return if family_leave? || sick_leave?
      if years.any?
        federal_missing = FederalCalendar.where(year: years).count != years.size
        regional_missing = region_id.present? &&
          RegionalCalendar.where(region_id:, year: years, complete: true).count != years.size
        self.calendar_unverified = federal_missing || regional_missing
      end
    end
  end

  def missing_calendars_message(years)
    return "Календарь #{years.first} года ещё не внесён" if years.one?

    "Календари #{years.join(', ')} годов ещё не внесены"
  end

  def dates_supported?
    supported_date?(starts_on) && supported_date?(ends_on)
  end

  def supported_date?(date)
    date.is_a?(Date) && SupportedCalendarPeriod::DATES.cover?(date)
  end

  def review!(new_status:, by:, comment:, legal_review: nil, family_registration: false)
    with_lock do
      raise InvalidTransition, "Сотрудник не может согласовать собственную заявку" if by&.id == employee_id
      lock_employee!
      authorized = if family_registration
        by&.active? && by.administrator? && family_leave?
      else
        by && employee&.manager_id == by.id && !family_leave?
      end
      raise ReviewNotAuthorized unless authorized
      raise InvalidTransition, "Рассмотреть можно только заявку на рассмотрении" unless pending?
      reserve_annual_leave! if new_status == :approved && annual_leave? && !annual_leave_bookings.exists?
      if new_status == :approved && sick_leave? && !full_calendar_days?
        raise InvalidTransition, "Больничный учитывается только полными календарными днями"
      end

      previous_status = status
      if new_status == :approved && (annual_leave? || family_registration)
        raise InvalidTransition, "Для ежегодного и семейного отпуска требуются полные календарные дни" unless full_calendar_days?
        attributes = (legal_review || {}).symbolize_keys
        create_legal_review!(**attributes, reviewer: by, annual: annual_leave?, confirmed_at: Time.current)
      end
      update!(status: new_status, reviewer: by, reviewed_at: Time.current,
        review_comment: comment)
      record_event!(family_registration ? :statutory_registered : new_status, by:, from_status: previous_status, comment:)
    end
  end

  def ends_on_is_not_before_starts_on
    return unless dates_supported?
    return if ends_on >= starts_on

    errors.add(:base, "Дата окончания не может быть раньше даты начала")
  end

  def reviewer_is_not_employee
    errors.add(:reviewer, "не может согласовать собственную заявку") if reviewer && reviewer == employee
  end

  def leave_type_is_active
    errors.add(:leave_type, "недоступен для оформления") if leave_type && !leave_type.active?
  end

  def period_does_not_overlap_active_request
    return if employee_id.blank? || !dates_supported?
    return unless pending? || approved? || recalled? || interrupted?

    conflict = overlapping_active_request
    errors.add(:base, self.class.overlap_error_message(conflict)) if conflict
  end

  def period_boundaries_are_in_order
    return unless dates_supported?
    return if starts_on < ends_on
    return unless starts_on == ends_on

    if precise_time?
      errors.add(:base, "Время окончания должно быть позже времени начала") if start_minute >= end_minute
      return
    end
    return unless starts_afternoon? && ends_morning?

    errors.add(:base, "Период отсутствия не может начаться после полудня и закончиться " \
      "до полудня того же дня. Выберите окончание «До конца дня» или укажите следующую дату")
  end

  def birthday_leave_is_one_full_day
    return unless leave_type&.code == "BIRTHDAY"
    return unless dates_supported? && ends_on >= starts_on
    if precise_time?
      return if starts_on == ends_on && start_minute.zero? && end_minute == MINUTES_PER_DAY

      errors.add(:base, "Выходной в день рождения можно оформить только на один полный день")
      return
    end
    return if start_part.nil? || end_part.nil?
    return if starts_on == ends_on && starts_morning? && ends_afternoon?

    errors.add(:base, "Выходной в день рождения можно оформить только на один полный день")
  end

  def duration_is_positive
    return if leave_type.blank? || !dates_supported?
    return if ends_on < starts_on
    return if precise_time? && starts_on == ends_on && start_minute >= end_minute
    return if starts_on == ends_on && starts_afternoon? && ends_morning?
    return unless statutory_excludes_holidays?

    duration = if new_record? && precise_time?
      duration_minutes
    elsif new_record?
      duration_half_days
    else
      duration_in_days
    end
    return if duration.nil? || duration.positive?

    errors.add(:base, "На эти даты оформить «#{leave_type.name}» не получится: " \
      "весь выбранный период приходится на праздничные дни, которые не засчитываются " \
      "в отпуск. Если вы отсутствуете из-за болезни, выберите «Больничный». " \
      "В остальных случаях укажите другие даты")
  end

  def time_slots_overlap?(other)
    period_start_minute < other.period_end_minute && other.period_start_minute < period_end_minute
  end

  def counted_calendar_date?(date)
    !statutory_excludes_holidays? || !PublicHoliday.on?(date, region_id:)
  end

  def record_created_event
    record_event!(:created, by: employee, from_status: nil, comment: employee_comment)
  end

  def record_calendar_unverified_event
    record_event!(:calendar_unverified, by: nil, from_status: status,
      comment: "Календарь года ещё не внесён; расчёт требует проверки администратора")
  end

  def record_event!(event_type, by:, from_status:, comment: nil)
    events.create!(event_type:, actor: by,
      from_status: from_status && self.class.statuses.fetch(from_status),
      to_status: self.class.statuses.fetch(status), comment:, occurred_at: Time.current)
  end
end
