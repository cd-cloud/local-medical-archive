import { describe, expect, it } from "vitest";
import { ENCOUNTER_TYPE_LABELS } from "./views/Encounters";

describe("ENCOUNTER_TYPE_LABELS", () => {
  it("与 iOS/Android 端就诊类型码表一致，包含检查检验 exam", () => {
    expect(ENCOUNTER_TYPE_LABELS).toEqual({
      outpatient: "门诊",
      emergency: "急诊",
      inpatient: "住院",
      exam: "检查检验",
      checkup: "体检",
      other: "其他",
    });
  });
});
