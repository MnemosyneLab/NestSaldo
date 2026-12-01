package domain

// NormalizeReviewPriority validates the three supported review priorities.
func NormalizeReviewPriority(value string) (string, bool) {
	switch value {
	case "p0":
		return "p0", true
	case "p1":
		return "p1", true
	case "p2":
		return "p2", true
	default:
		return "", false
	}
}

func ReviewPriorityRank(value string) int {
	priority, _ := NormalizeReviewPriority(value)
	switch priority {
	case "p0":
		return 0
	case "p1":
		return 1
	default:
		return 2
	}
}
