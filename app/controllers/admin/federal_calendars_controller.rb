module Admin
  class FederalCalendarsController < ApplicationController
    before_action :require_administrator
    before_action :set_calendar, only: %i[edit update]

    def index
      @calendars = FederalCalendar.order(year: :desc)
    end

    def import
      unless [ nil, "0", "1" ].include?(params[:replace])
        raise ActionController::BadRequest,
          "Invalid replace flag; expected 0 or 1. Example: replace=1 with calendar_file=<JSON file>"
      end

      upload = params[:calendar_file]
      unless upload.is_a?(ActionDispatch::Http::UploadedFile)
        raise FederalCalendarImporter::InvalidFile, "Выберите файл JSON"
      end

      calendar = FederalCalendarImporter.call(upload.tempfile, replace: params[:replace] == "1")
      redirect_to admin_federal_calendars_path, notice: "Календарь #{calendar.year} года импортирован."
    rescue FederalCalendarImporter::InvalidFile => error
      @import_error = error.message
      @calendars = FederalCalendar.order(year: :desc)
      render :index, status: :unprocessable_entity
    end

    def new
      year = Date.current.year
      year += 1 while FederalCalendar.exists?(year:) && year < SupportedCalendarPeriod::YEARS.last
      @calendar = FederalCalendar.new(year:,
        public_holidays: RussianFederalHoliday.fixed_dates_for(year))
    end

    def create
      @calendar = FederalCalendar.new(calendar_params(include_year: true))
      if @calendar.save
        redirect_to admin_federal_calendars_path, notice: "Федеральный календарь сохранён."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      attributes = calendar_params(include_year: false)
      saved = FederalCalendar.with_year_lock(@calendar.year) { @calendar.reload.update(attributes) }
      if saved
        redirect_to admin_federal_calendars_path, notice: "Федеральный календарь обновлён."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    private

    def require_administrator
      head :forbidden unless Current.user.administrator?
    end

    def set_calendar
      @calendar = FederalCalendar.find(params[:id])
    end

    def calendar_params(include_year:)
      fields = %i[legal_basis public_holidays_input transfers_input]
      fields.unshift(:year) if include_year
      raw = params[:federal_calendar]
      raise ActionController::ParameterMissing, :federal_calendar unless raw.is_a?(ActionController::Parameters)

      require_known_fields!(raw, *fields, container: "federal_calendar",
        example: '{"federal_calendar":{"year":"2026","legal_basis":"НПА",' \
          '"public_holidays_input":"2026-01-01","transfers_input":""}}')
      require_string_fields!(raw, *fields)
      params.expect(federal_calendar: fields)
    end
  end
end
