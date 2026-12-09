"""Per-stream iOS csv headers, keyed by the stream name used in phone file names (<patient>_<type>_<ms>.csv).

Source: beiwe-backend constants/data_processing_constants.py REFERENCE_UPLOAD_HEADERS[...][IOS_API], copied 2026-12-01.
File-name type strings: backend constants/data_stream_constants.py UPLOAD_FILE_TYPE_MAPPING (backend stream in comments).
"""

REFERENCE_HEADERS = {
    "accel": "timestamp,accuracy,x,y,z",  # ACCELEROMETER
    "devicemotion": (  # DEVICEMOTION
        "timestamp,roll,pitch,yaw,rotation_rate_x,rotation_rate_y,rotation_rate_z,gravity_x,gravity_y,gravity_z,"
        "user_accel_x,user_accel_y,user_accel_z,magnetic_field_calibration_accuracy,magnetic_field_x,magnetic_field_y,"
        "magnetic_field_z"
    ),
    "gps": "timestamp,latitude,longitude,altitude,accuracy",  # GPS
    "gyro": "timestamp,x,y,z",  # GYRO
    "ios_log": "timestamp,launchId,memory,battery,event,msg,d1,d2,d3,d4",  # IOS_LOG_FILE
    "magnetometer": "timestamp,x,y,z",  # MAGNETOMETER
    "powerState": "timestamp,event,level",  # POWER_STATE
    "proximity": "timestamp,event",  # PROXIMITY
    "reachability": "timestamp,event",  # REACHABILITY
    "surveyTimings": "timestamp,question id,question type,question text,question answer options,answer,event",  # SURVEY_TIMINGS
}

# The backend has no reference for survey answers (commented out in REFERENCE_UPLOAD_HEADERS: "we don't chunk survey
# answers"); this is the backend's commented-out line, also the Android header.
SURVEY_ANSWERS_HEADER = "question id,question type,question text,question answer options,answer"
REFERENCE_HEADERS["surveyAnswers"] = SURVEY_ANSWERS_HEADER

# Streams whose rows start with a timestamp (surveyAnswers has none).
NO_TIMESTAMP_STREAMS = {"surveyAnswers"}


def columns(stream: str) -> int:
    return len(REFERENCE_HEADERS[stream].split(","))
